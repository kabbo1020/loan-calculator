#!/usr/bin/env perl
use strict;
use warnings;

# loan_calculator.pl - EMI / loan repayment calculator (Perl 5, core only)
#
# Calculates monthly EMI (equated monthly installment), total interest,
# total payable, a full amortization schedule, extra-payment savings,
# side-by-side loan-offer comparison, and income-based affordability.
#
# Only core modules are used: Getopt::Long, JSON::PP, POSIX.
# The core subroutines are testable: this file can be require()d from a
# test script without running the CLI (see the `unless (caller)` guard
# at the bottom).

use Getopt::Long qw(GetOptions);
use JSON::PP ();
use POSIX qw(floor);

our $VERSION = '1.00';

# ---------------------------------------------------------------------------
# Small numeric helpers
# ---------------------------------------------------------------------------

# Round to cents (2 decimal places), half up, for non-negative amounts.
# A tiny epsilon counters binary floating-point representation error
# (e.g. 8884.875 stored as 8884.874999...).
sub round2 {
    my ($x) = @_;
    my $sign = $x < 0 ? -1 : 1;
    return $sign * floor( abs($x) * 100 + 0.5 + 1e-7 ) / 100;
}

# Floor to cents (used for "maximum affordable loan" so the EMI of the
# result never exceeds the budget because of rounding up).
sub floor2 {
    my ($x) = @_;
    return floor( $x * 100 + 1e-9 ) / 100;
}

# Format an amount with thousands separators and a currency marker.
# Single-character symbols attach directly ($1,234.00, €1,234.00);
# multi-letter codes get a space (Tk 1,234.00, Rs 1,234.00).
sub format_money {
    my ( $amount, $currency ) = @_;
    $currency = '$' unless defined $currency && length $currency;
    my $negative = $amount < 0;
    my $text     = sprintf '%.2f', abs($amount);
    my ( $int_part, $frac_part ) = split /\./, $text;
    $int_part =~ s/(\d)(?=(\d{3})+$)/$1,/g;
    my $number = "$int_part.$frac_part";
    my $prefix = $currency =~ /\A[A-Za-z]{2,}\z/ ? "$currency " : $currency;
    return ( $negative ? '-' : '' ) . $prefix . $number;
}

# Trim leading/trailing whitespace.
sub _trim {
    my ($s) = @_;
    $s = '' unless defined $s;
    $s =~ s/\A\s+//;
    $s =~ s/\s+\z//;
    return $s;
}

# ---------------------------------------------------------------------------
# Date helpers (start date / payoff date), no non-core modules needed
# ---------------------------------------------------------------------------

sub is_leap_year {
    my ($y) = @_;
    return ( $y % 4 == 0 && $y % 100 != 0 ) || $y % 400 == 0;
}

sub days_in_month {
    my ( $y, $m ) = @_;
    my @days = ( 31, is_leap_year($y) ? 29 : 28, 31, 30, 31, 30,
                 31, 31, 30, 31, 30, 31 );
    return $days[ $m - 1 ];
}

# Parse and validate a YYYY-MM-DD date. Returns ($year, $month, $day)
# or dies with a friendly message.
sub parse_date {
    my ($str) = @_;
    die "date must be in YYYY-MM-DD format (got '$str')\n"
        unless defined $str && $str =~ /\A(\d{4})-(\d{2})-(\d{2})\z/;
    my ( $y, $m, $d ) = ( $1 + 0, $2 + 0, $3 + 0 );
    die "invalid date '$str': month must be 01-12\n" if $m < 1 || $m > 12;
    die "invalid date '$str': day out of range for that month\n"
        if $d < 1 || $d > days_in_month( $y, $m );
    return ( $y, $m, $d );
}

# Add a number of months to a YYYY-MM-DD date, clamping the day to the
# end of the target month (2026-01-31 + 1 month = 2026-02-28).
sub add_months {
    my ( $date_str, $offset ) = @_;
    my ( $y, $m, $d ) = parse_date($date_str);
    my $total = $y * 12 + ( $m - 1 ) + $offset;
    my $ny    = floor( $total / 12 );
    my $nm    = $total % 12 + 1;
    my $nd    = $d > days_in_month( $ny, $nm ) ? days_in_month( $ny, $nm ) : $d;
    return sprintf '%04d-%02d-%02d', $ny, $nm, $nd;
}

# ---------------------------------------------------------------------------
# Core loan math
# ---------------------------------------------------------------------------

# Monthly EMI for a principal, annual interest rate (percent) and tenure
# in months:  EMI = P * r * (1+r)^n / ((1+r)^n - 1),  r = annual / 1200.
# A 0% loan simply splits the principal evenly. Result rounded to cents.
sub emi {
    my ( $principal, $annual_rate_percent, $months ) = @_;
    die "principal must be greater than 0\n"
        unless defined $principal && $principal > 0;
    die "interest rate must be 0 or greater\n"
        unless defined $annual_rate_percent && $annual_rate_percent >= 0;
    die "tenure must be at least 1 month\n"
        unless defined $months && $months >= 1;

    return round2( $principal / $months ) if $annual_rate_percent == 0;

    my $r      = $annual_rate_percent / 1200;
    my $factor = ( 1 + $r )**$months;
    return round2( $principal * $r * $factor / ( $factor - 1 ) );
}

# Reverse calculation: the largest loan whose EMI equals $monthly_payment
# at the given rate/tenure. Floored to cents (see floor2).
sub max_loan_for_emi {
    my ( $monthly_payment, $annual_rate_percent, $months ) = @_;
    die "monthly payment must be greater than 0\n"
        unless defined $monthly_payment && $monthly_payment > 0;
    die "interest rate must be 0 or greater\n"
        unless defined $annual_rate_percent && $annual_rate_percent >= 0;
    die "tenure must be at least 1 month\n"
        unless defined $months && $months >= 1;

    return floor2( $monthly_payment * $months ) if $annual_rate_percent == 0;

    my $r      = $annual_rate_percent / 1200;
    my $factor = ( 1 + $r )**$months;
    return floor2( $monthly_payment * ( $factor - 1 ) / ( $r * $factor ) );
}

# Build a full amortization schedule.
# Options (hashref):
#   principal, annual_rate (percent), months   - required
#   extra_monthly  - extra principal paid every month (default 0)
#   lump_sum       - one-time extra principal payment (default 0)
#   lump_month     - month number the lump sum is paid in
#   start_date     - YYYY-MM-DD of the FIRST payment (optional)
# Each row: { month, date, payment, interest, principal, extra, balance }
# Interest and balances are rounded to cents each month and the final
# payment is adjusted so the closing balance is exactly 0.
sub amortization_schedule {
    my ($opt) = @_;
    my $principal = $opt->{principal};
    my $rate      = $opt->{annual_rate};
    my $months    = $opt->{months};
    my $extra_m   = $opt->{extra_monthly} // 0;
    my $lump      = $opt->{lump_sum}      // 0;
    my $lump_at   = $opt->{lump_month};

    die "extra monthly payment must be 0 or greater\n" if $extra_m < 0;
    die "lump sum must be 0 or greater\n"              if $lump < 0;
    if ( $lump > 0 ) {
        die "a lump sum needs --lump-month (the month it is paid in)\n"
            unless defined $lump_at;
        die "lump-sum month must be between 1 and $months\n"
            if $lump_at < 1 || $lump_at > $months;
    }
    parse_date( $opt->{start_date} ) if defined $opt->{start_date};

    my $monthly = emi( $principal, $rate, $months );
    my $r       = $rate / 1200;

    if ( $rate > 0 && $monthly <= round2( $principal * $r ) && $extra_m == 0 ) {
        die "monthly payment does not cover the monthly interest; "
          . "shorten the tenure or lower the rate\n";
    }

    my @rows;
    my $balance = round2($principal);
    for my $month ( 1 .. $months ) {
        last if $balance <= 0;
        my $interest         = round2( $balance * $r );
        my $regular_principal = round2( $monthly - $interest );
        my $extra_desired    = $extra_m + ( $lump > 0 && $month == $lump_at ? $lump : 0 );
        my $wanted_principal = round2( $regular_principal + $extra_desired );

        my ( $principal_paid, $extra_applied );
        if ( $month == $months || $wanted_principal >= $balance ) {
            # Final payment: clear the balance exactly.
            $principal_paid = $balance;
            my $over = round2( $principal_paid - $regular_principal );
            $extra_applied = $over > 0
                ? ( $over < $extra_desired ? $over : round2($extra_desired) )
                : 0;
        }
        else {
            $principal_paid = $wanted_principal;
            $extra_applied  = round2($extra_desired);
        }
        my $payment = round2( $interest + $principal_paid );
        $balance = round2( $balance - $principal_paid );

        push @rows, {
            month     => $month,
            date      => defined $opt->{start_date}
                           ? add_months( $opt->{start_date}, $month - 1 )
                           : undef,
            payment   => $payment,
            interest  => $interest,
            principal => $principal_paid,
            extra     => $extra_applied,
            balance   => $balance,
        };
    }
    return \@rows;
}

# Totals for a schedule: months actually taken, total interest,
# total principal repaid, total of all payments.
sub schedule_totals {
    my ($rows) = @_;
    my ( $interest, $principal, $payments ) = ( 0, 0, 0 );
    for my $row (@$rows) {
        $interest  += $row->{interest};
        $principal += $row->{principal};
        $payments  += $row->{payment};
    }
    return {
        months          => scalar(@$rows),
        total_interest  => round2($interest),
        total_principal => round2($principal),
        total_payments  => round2($payments),
    };
}

# Group a schedule into per-year rows:
# { year, payments, interest, principal, balance } (balance = year-end).
sub yearly_summary {
    my ($rows) = @_;
    my @years;
    for my $row (@$rows) {
        my $year = int( ( $row->{month} - 1 ) / 12 );    # 0-based index
        $years[$year] ||= {
            year      => $year + 1,
            payments  => 0,
            interest  => 0,
            principal => 0,
            balance   => 0,
        };
        $years[$year]{payments}  += $row->{payment};
        $years[$year]{interest}  += $row->{interest};
        $years[$year]{principal} += $row->{principal};
        $years[$year]{balance}    = $row->{balance};
    }
    for my $y (@years) {
        $y->{$_} = round2( $y->{$_} ) for qw(payments interest principal balance);
    }
    return \@years;
}

# Approximate effective annual rate (percent) once an up-front processing
# fee is counted: the rate at which the present value of the EMI stream
# equals the net amount received (principal - fee). Solved by bisection.
# With no fee this returns the nominal annual rate unchanged.
sub effective_annual_rate {
    my ( $principal, $fee, $monthly_payment, $months ) = @_;
    return 0 if $monthly_payment <= 0 || $months < 1;
    my $net = $principal - $fee;
    die "processing fee must be smaller than the loan amount\n" if $net <= 0;
    return 0 if $fee == 0 && $monthly_payment * $months <= $principal + 0.005;

    my $pv = sub {
        my ($rm) = @_;
        return $monthly_payment * $months if $rm == 0;
        return $monthly_payment * ( 1 - ( 1 + $rm )**( -$months ) ) / $rm;
    };
    return 0 if $pv->(0) <= $net;

    my ( $lo, $hi ) = ( 0, 1 );    # monthly rate bracket: 0% .. 100%/month
    for ( 1 .. 100 ) {
        my $mid = ( $lo + $hi ) / 2;
        if ( $pv->($mid) > $net ) { $lo = $mid } else { $hi = $mid }
    }
    return ( $lo + $hi ) / 2 * 12 * 100;
}

# ---------------------------------------------------------------------------
# Compare mode
# ---------------------------------------------------------------------------

# Parse one offer string:  "Name:principal:rate:tenure[:fee_percent]"
# Tenure is in years by default, or use a suffix: 5y = 5 years, 60m = 60
# months. Examples: "Bank A:500000:9.5:5"  "Bank B:500000:10:48m:1"
sub parse_compare_offer {
    my ($str) = @_;
    my @parts = map { _trim($_) } split /:/, $str, -1;
    die "compare offer '$str' must look like "
      . "\"Name:principal:rate:tenure\" or \"Name:principal:rate:tenure:fee_percent\"\n"
        unless @parts == 4 || @parts == 5;
    my ( $name, $principal, $rate, $tenure, $fee_percent ) = @parts;
    die "compare offer '$str': name must not be empty\n" unless length $name;
    die "compare offer '$str': principal must be a number greater than 0\n"
        unless $principal =~ /\A\d+(?:\.\d+)?\z/ && $principal > 0;
    die "compare offer '$str': rate must be a number, 0 or greater\n"
        unless $rate =~ /\A\d+(?:\.\d+)?\z/;
    die "compare offer '$str': tenure must look like 5, 5y or 60m\n"
        unless $tenure =~ /\A(\d+(?:\.\d+)?)([ym])?\z/i;
    my ( $tenure_value, $unit ) = ( $1 + 0, lc( $2 // 'y' ) );
    my $months = $unit eq 'm' ? $tenure_value : $tenure_value * 12;
    die "compare offer '$str': tenure must be a whole number of months, at least 1\n"
        if $months < 1 || abs( $months - int($months) ) > 1e-9;
    $fee_percent = 0 unless defined $fee_percent;
    die "compare offer '$str': fee percent must be a number, 0 or greater\n"
        unless $fee_percent =~ /\A\d+(?:\.\d+)?\z/;

    return {
        name         => $name,
        principal    => $principal + 0,
        annual_rate  => $rate + 0,
        months       => int($months),
        fee_percent  => $fee_percent + 0,
    };
}

# Compute EMI / totals for each offer and rank by total cost
# (all payments + processing fee), cheapest first. Returns a new
# arrayref of offer hashrefs with computed fields and a rank.
sub compare_offers {
    my ($offers) = @_;
    my @computed;
    for my $offer (@$offers) {
        my $rows   = amortization_schedule($offer);
        my $totals = schedule_totals($rows);
        my $fee    = round2( $offer->{principal} * ( $offer->{fee_percent} // 0 ) / 100 );
        push @computed, {
            %$offer,
            emi            => emi( $offer->{principal}, $offer->{annual_rate}, $offer->{months} ),
            fee            => $fee,
            total_interest => $totals->{total_interest},
            total_payments => $totals->{total_payments},
            total_cost     => round2( $totals->{total_payments} + $fee ),
        };
    }
    @computed = sort {
        $a->{total_cost} <=> $b->{total_cost}
          || $a->{emi} <=> $b->{emi}
          || $a->{name} cmp $b->{name}
    } @computed;
    $computed[$_]{rank} = $_ + 1 for 0 .. $#computed;
    return \@computed;
}

# ---------------------------------------------------------------------------
# Affordability
# ---------------------------------------------------------------------------

# Given a monthly income, the share of it that may go to EMI (percent),
# a rate and a tenure: maximum EMI and maximum loan amount.
sub affordability {
    my ( $monthly_income, $income_percent, $annual_rate, $months ) = @_;
    die "monthly income must be greater than 0\n"
        unless defined $monthly_income && $monthly_income > 0;
    die "income percent must be greater than 0 and at most 100\n"
        unless defined $income_percent && $income_percent > 0 && $income_percent <= 100;
    my $max_emi = round2( $monthly_income * $income_percent / 100 );
    return {
        monthly_income => round2($monthly_income),
        income_percent => $income_percent + 0,
        max_emi        => $max_emi,
        max_loan       => max_loan_for_emi( $max_emi, $annual_rate, $months ),
        annual_rate    => $annual_rate + 0,
        months         => $months + 0,
    };
}

# ---------------------------------------------------------------------------
# CSV export
# ---------------------------------------------------------------------------

sub write_csv {
    my ( $file, $rows ) = @_;
    open my $fh, '>', $file or die "cannot write CSV file '$file': $!\n";
    print {$fh} "month,date,payment,interest,principal,extra,balance\n";
    for my $row (@$rows) {
        printf {$fh} "%d,%s,%.2f,%.2f,%.2f,%.2f,%.2f\n",
            $row->{month}, $row->{date} // '', $row->{payment},
            $row->{interest}, $row->{principal}, $row->{extra}, $row->{balance};
    }
    close $fh or die "cannot close CSV file '$file': $!\n";
    return 1;
}

# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

sub help_text {
    return <<'HELP';
loan_calculator.pl - EMI / loan repayment calculator (Perl 5, core only)

USAGE
  perl loan_calculator.pl --principal 500000 --rate 9.5 --years 5 [options]

LOAN INPUTS
  --principal AMOUNT     Loan amount (aliases: --amount, --loan-amount)
  --price AMOUNT         Purchase price; combine with --down-payment
  --down-payment AMOUNT  Down payment; loan = price - down payment
  --rate PERCENT         Annual interest rate in percent (0 allowed)
  --years YEARS          Tenure in years (e.g. 5 or 2.5)
  --months MONTHS        Tenure in months; may be combined with --years
  --fee-percent PERCENT  Processing fee as % of the loan amount
  --fee AMOUNT           Processing fee as a flat amount (adds to % fee)
  --currency SYMBOL      Currency marker for output (default $; try Tk, Rs, €)
  --start-date DATE      First payment date, YYYY-MM-DD (enables payoff date)

OUTPUT OPTIONS
  --schedule             Print the full month-by-month amortization schedule
  --yearly               Print a year-by-year summary
  --csv FILE             Write the amortization schedule to a CSV file
  --json                 Print results as JSON instead of text

EXTRA PAYMENTS (simulation vs. the baseline loan)
  --extra-monthly AMOUNT Extra principal paid every month
  --lump-sum AMOUNT      One-time extra principal payment
  --lump-month MONTH     Month number in which the lump sum is paid

COMPARE LOAN OFFERS (repeat --compare for each offer, 2 or more)
  --compare "Name:principal:rate:tenure[:fee_percent]"
                         Tenure in years, or suffix y/m (5y, 60m).
                         Offers are ranked by total cost (payments + fee).

AFFORDABILITY
  --income AMOUNT        Monthly income
  --income-percent PCT   Share of income allowed for EMI (default 40)
                         With --rate and tenure, reports max EMI and the
                         maximum loan amount. With a loan too, also shows
                         the EMI as a percentage of income.

  --help                 Show this help

EXAMPLES
  # Basic EMI: 500,000 at 9.5% for 5 years
  perl loan_calculator.pl --principal 500000 --rate 9.5 --years 5

  # Home loan with down payment, fee, schedule, CSV and payoff date
  perl loan_calculator.pl --price 6000000 --down-payment 1200000 \
      --rate 8.5 --years 20 --fee-percent 0.5 --currency Tk \
      --start-date 2027-01-01 --schedule --yearly --csv schedule.csv

  # What if I pay 5,000 extra every month plus a lump sum in month 12?
  perl loan_calculator.pl --principal 500000 --rate 9.5 --years 5 \
      --extra-monthly 5000 --lump-sum 50000 --lump-month 12

  # Compare three bank offers
  perl loan_calculator.pl --compare "Bank A:500000:9.5:5" \
      --compare "Bank B:500000:10:4" --compare "Bank C:500000:9:60m:1"

  # How much loan can I afford on a 80,000/month income?
  perl loan_calculator.pl --income 80000 --income-percent 40 \
      --rate 9.5 --years 5

  # Machine-readable output
  perl loan_calculator.pl --principal 100000 --rate 12 --months 12 --json
HELP
}

sub _fail {
    my ($message) = @_;
    $message =~ s/\s+\z//;
    print STDERR "Error: $message\n";
    print STDERR "Run with --help for usage and examples.\n";
    return 2;
}

sub _print_schedule {
    my ( $rows, $currency ) = @_;
    my $has_date = defined $rows->[0]{date};
    print "\nAmortization schedule\n";
    if ($has_date) {
        printf "%6s  %-12s %14s %14s %14s %14s\n",
            'Month', 'Date', 'Payment', 'Interest', 'Principal', 'Balance';
    }
    else {
        printf "%6s  %14s %14s %14s %14s\n",
            'Month', 'Payment', 'Interest', 'Principal', 'Balance';
    }
    for my $row (@$rows) {
        if ($has_date) {
            printf "%6d  %-12s %14s %14s %14s %14s\n",
                $row->{month}, $row->{date},
                format_money( $row->{payment},   $currency ),
                format_money( $row->{interest},  $currency ),
                format_money( $row->{principal}, $currency ),
                format_money( $row->{balance},   $currency );
        }
        else {
            printf "%6d  %14s %14s %14s %14s\n",
                $row->{month},
                format_money( $row->{payment},   $currency ),
                format_money( $row->{interest},  $currency ),
                format_money( $row->{principal}, $currency ),
                format_money( $row->{balance},   $currency );
        }
    }
    return;
}

sub _print_yearly {
    my ( $years, $currency ) = @_;
    print "\nYearly summary\n";
    printf "%6s  %14s %14s %14s %14s\n",
        'Year', 'Payments', 'Interest', 'Principal', 'Balance';
    for my $y (@$years) {
        printf "%6d  %14s %14s %14s %14s\n",
            $y->{year},
            format_money( $y->{payments},  $currency ),
            format_money( $y->{interest},  $currency ),
            format_money( $y->{principal}, $currency ),
            format_money( $y->{balance},   $currency );
    }
    return;
}

sub _json_out {
    my ($data) = @_;
    my $json = JSON::PP->new->canonical(1)->pretty(1);
    print $json->encode($data);
    return;
}

sub main {
    my (@argv) = @_;
    my %opt;
    my $parsed = do {
        local @ARGV = @argv;
        GetOptions(
            \%opt,
            'principal|amount|loan-amount=f',
            'price=f',
            'down-payment=f',
            'rate|annual-rate=f',
            'years=f',
            'months=i',
            'fee-percent=f',
            'fee=f',
            'currency=s',
            'start-date=s',
            'schedule',
            'yearly',
            'csv=s',
            'json',
            'extra-monthly=f',
            'lump-sum=f',
            'lump-month=i',
            'compare=s@',
            'income=f',
            'income-percent=f',
            'help|h',
        );
    };
    return _fail('could not parse the options above') unless $parsed;
    if ( $opt{help} ) {
        print help_text();
        return 0;
    }

    my $currency = $opt{currency} // '$';

    my $result = eval {
        # ---- Compare mode -------------------------------------------------
        if ( $opt{compare} && @{ $opt{compare} } ) {
            die "compare mode needs at least 2 offers (repeat --compare)\n"
                if @{ $opt{compare} } < 2;
            die "--csv is only available for a single loan, not compare mode\n"
                if defined $opt{csv};
            my @offers = map { parse_compare_offer($_) } @{ $opt{compare} };
            my $ranked = compare_offers( \@offers );

            if ( $opt{json} ) {
                _json_out( { mode => 'compare', currency => $currency, offers => $ranked } );
                return 0;
            }
            print "Loan offer comparison (ranked by total cost, cheapest first)\n";
            print "Note: compare offers with the same amount; a shorter tenure\n";
            print "usually costs less overall but has a higher monthly EMI.\n\n";
            printf "%4s  %-16s %10s %6s %8s %14s %14s %14s %14s\n",
                'Rank', 'Offer', 'Principal', 'Rate%', 'Months',
                'Monthly EMI', 'Fee', 'Total interest', 'Total cost';
            for my $o (@$ranked) {
                printf "%4d  %-16s %10s %6.2f %8d %14s %14s %14s %14s\n",
                    $o->{rank}, substr( $o->{name}, 0, 16 ),
                    format_money( $o->{principal}, $currency ),
                    $o->{annual_rate}, $o->{months},
                    format_money( $o->{emi},            $currency ),
                    format_money( $o->{fee},            $currency ),
                    format_money( $o->{total_interest}, $currency ),
                    format_money( $o->{total_cost},     $currency );
            }
            my $best = $ranked->[0];
            printf "\nCheapest overall: %s (total cost %s, EMI %s/month)\n",
                $best->{name},
                format_money( $best->{total_cost}, $currency ),
                format_money( $best->{emi},        $currency );
            if ( @$ranked > 1 ) {
                printf "That saves %s versus the most expensive offer (%s).\n",
                    format_money( $ranked->[-1]{total_cost} - $best->{total_cost}, $currency ),
                    $ranked->[-1]{name};
            }
            return 0;
        }

        # ---- Shared inputs: rate and tenure ------------------------------
        die "--rate is required (annual interest rate in percent; 0 is allowed)\n"
            unless defined $opt{rate};
        die "--rate must be between 0 and 100\n"
            if $opt{rate} < 0 || $opt{rate} > 100;
        my $months = 0;
        if ( defined $opt{years} ) {
            die "--years must be greater than 0\n" if $opt{years} <= 0;
            my $from_years = $opt{years} * 12;
            die "--years must add up to a whole number of months (use --months for odd tenures)\n"
                if abs( $from_years - int( $from_years + 0.5 ) ) > 1e-9;
            $months += int( $from_years + 0.5 );
        }
        if ( defined $opt{months} ) {
            die "--months must be greater than 0\n" if $opt{months} <= 0;
            $months += $opt{months};
        }
        die "tenure is required: give --years and/or --months\n" if $months < 1;
        die "tenure must be at most 600 months (50 years)\n" if $months > 600;
        parse_date( $opt{'start-date'} ) if defined $opt{'start-date'};

        # ---- Affordability-only mode --------------------------------------
        my $has_loan = defined $opt{principal} || defined $opt{price};
        if ( defined $opt{income} && !$has_loan ) {
            die "--csv needs a loan; affordability mode has no schedule\n"
                if defined $opt{csv};
            my $aff = affordability(
                $opt{income}, $opt{'income-percent'} // 40, $opt{rate}, $months );
            if ( $opt{json} ) {
                _json_out( { mode => 'affordability', currency => $currency, %$aff } );
                return 0;
            }
            print "Loan affordability\n";
            printf "Monthly income:        %s\n", format_money( $aff->{monthly_income}, $currency );
            printf "EMI budget:            %.2f%% of income\n", $aff->{income_percent};
            printf "Maximum monthly EMI:   %s\n", format_money( $aff->{max_emi}, $currency );
            printf "Interest rate / tenure: %.2f%% per year for %d months\n",
                $aff->{annual_rate}, $aff->{months};
            printf "Maximum loan amount:   %s\n", format_money( $aff->{max_loan}, $currency );
            return 0;
        }

        # ---- Single-loan mode ---------------------------------------------
        die "give --principal AMOUNT, or --price with --down-payment\n"
            unless $has_loan;
        die "give either --principal or --price/--down-payment, not both\n"
            if defined $opt{principal} && defined $opt{price};
        my ( $principal, $price, $down_payment );
        if ( defined $opt{price} ) {
            $price        = $opt{price};
            $down_payment = $opt{'down-payment'} // 0;
            die "--price must be greater than 0\n"        if $price <= 0;
            die "--down-payment must be 0 or greater\n"  if $down_payment < 0;
            die "--down-payment must be smaller than --price\n"
                if $down_payment >= $price;
            $principal = round2( $price - $down_payment );
        }
        else {
            die "--down-payment only makes sense together with --price\n"
                if defined $opt{'down-payment'};
            $principal = $opt{principal};
            die "--principal must be greater than 0\n" if $principal <= 0;
        }

        my $fee_percent = $opt{'fee-percent'} // 0;
        my $fee_flat    = $opt{fee}           // 0;
        die "--fee-percent must be 0 or greater\n" if $fee_percent < 0;
        die "--fee must be 0 or greater\n"         if $fee_flat < 0;
        my $fee = round2( $principal * $fee_percent / 100 + $fee_flat );
        die "processing fee must be smaller than the loan amount\n"
            if $fee >= $principal && $fee > 0;

        my $extra_monthly = $opt{'extra-monthly'} // 0;
        my $lump_sum      = $opt{'lump-sum'}      // 0;
        die "--extra-monthly must be 0 or greater\n" if $extra_monthly < 0;
        die "--lump-sum must be 0 or greater\n"      if $lump_sum < 0;
        die "--lump-month needs a --lump-sum amount\n"
            if defined $opt{'lump-month'} && $lump_sum <= 0;
        my $has_extra = $extra_monthly > 0 || $lump_sum > 0;

        my %loan = (
            principal   => $principal,
            annual_rate => $opt{rate},
            months      => $months,
            start_date  => $opt{'start-date'},
        );
        my $baseline_rows   = amortization_schedule( \%loan );
        my $baseline        = schedule_totals($baseline_rows);
        my $monthly_emi     = emi( $principal, $opt{rate}, $months );
        my $total_payable   = round2( $baseline->{total_payments} + $fee );
        my $payoff_date     = defined $opt{'start-date'}
            ? add_months( $opt{'start-date'}, $baseline->{months} - 1 )
            : undef;

        my ( $extra_rows, $extra_totals, $extra_payoff );
        if ($has_extra) {
            $extra_rows = amortization_schedule( {
                %loan,
                extra_monthly => $extra_monthly,
                lump_sum      => $lump_sum,
                lump_month    => $opt{'lump-month'},
            } );
            $extra_totals = schedule_totals($extra_rows);
            $extra_payoff = defined $opt{'start-date'}
                ? add_months( $opt{'start-date'}, $extra_totals->{months} - 1 )
                : undef;
        }

        # The schedule shown/exported is the extra-payment one when an
        # extra-payment simulation was requested, else the baseline.
        my $shown_rows = $has_extra ? $extra_rows : $baseline_rows;
        my $years      = yearly_summary($shown_rows);

        my $aff;
        if ( defined $opt{income} ) {
            $aff = affordability(
                $opt{income}, $opt{'income-percent'} // 40, $opt{rate}, $months );
        }

        write_csv( $opt{csv}, $shown_rows ) if defined $opt{csv};

        if ( $opt{json} ) {
            my %data = (
                mode            => 'loan',
                currency        => $currency,
                principal       => round2($principal),
                annual_rate     => $opt{rate} + 0,
                months          => $months,
                monthly_emi     => $monthly_emi,
                total_interest  => $baseline->{total_interest},
                total_payments  => $baseline->{total_payments},
                processing_fee  => $fee,
                total_payable   => $total_payable,
                payoff_date     => $payoff_date,
            );
            $data{price}        = round2($price)        if defined $price;
            $data{down_payment} = round2($down_payment) if defined $down_payment;
            if ( $fee > 0 ) {
                $data{effective_annual_rate} = round2(
                    effective_annual_rate( $principal, $fee, $monthly_emi, $months ) );
            }
            if ($has_extra) {
                $data{extra_payment} = {
                    extra_monthly     => round2($extra_monthly),
                    lump_sum          => round2($lump_sum),
                    lump_month        => $opt{'lump-month'},
                    months_taken      => $extra_totals->{months},
                    months_saved      => $baseline->{months} - $extra_totals->{months},
                    total_interest    => $extra_totals->{total_interest},
                    interest_saved    => round2(
                        $baseline->{total_interest} - $extra_totals->{total_interest} ),
                    total_payable     => round2( $extra_totals->{total_payments} + $fee ),
                    payoff_date       => $extra_payoff,
                };
            }
            if ($aff) {
                $data{affordability} = {
                    %$aff,
                    emi_percent_of_income => round2( $monthly_emi / $opt{income} * 100 ),
                };
            }
            $data{schedule}       = $shown_rows if $opt{schedule};
            $data{yearly_summary} = $years      if $opt{yearly};
            $data{csv_file}       = $opt{csv}   if defined $opt{csv};
            _json_out( \%data );
            return 0;
        }

        print "Loan calculator\n";
        if ( defined $price ) {
            printf "Price:                 %s\n", format_money( $price, $currency );
            printf "Down payment:          %s\n", format_money( $down_payment, $currency );
        }
        printf "Loan amount:           %s\n", format_money( $principal, $currency );
        printf "Annual interest rate:  %.2f%%\n", $opt{rate};
        printf "Tenure:                %d months (%.2f years)\n", $months, $months / 12;
        printf "Monthly EMI:           %s\n", format_money( $monthly_emi, $currency );
        printf "Total interest:        %s\n", format_money( $baseline->{total_interest}, $currency );
        printf "Total of payments:     %s\n", format_money( $baseline->{total_payments}, $currency );
        if ( $fee > 0 ) {
            printf "Processing fee:        %s\n", format_money( $fee, $currency );
            printf "Effective annual rate incl. fee: %.2f%% (approx.)\n",
                effective_annual_rate( $principal, $fee, $monthly_emi, $months );
        }
        printf "Total payable:         %s\n", format_money($total_payable, $currency);
        printf "Payoff date:           %s\n", $payoff_date if defined $payoff_date;

        if ($has_extra) {
            print "\nWith extra payments";
            printf " (%s/month", format_money( $extra_monthly, $currency )
                if $extra_monthly > 0;
            printf "%slump sum %s in month %d",
                ( $extra_monthly > 0 ? ' + ' : ' (' ),
                format_money( $lump_sum, $currency ), $opt{'lump-month'}
                if $lump_sum > 0;
            print "):\n";
            printf "Payoff in:             %d months (%d months sooner)\n",
                $extra_totals->{months},
                $baseline->{months} - $extra_totals->{months};
            printf "Total interest:        %s\n",
                format_money( $extra_totals->{total_interest}, $currency );
            printf "Interest saved:        %s\n",
                format_money( $baseline->{total_interest} - $extra_totals->{total_interest}, $currency );
            printf "Total payable:         %s\n",
                format_money( $extra_totals->{total_payments} + $fee, $currency );
            printf "Payoff date:           %s\n", $extra_payoff if defined $extra_payoff;
        }

        if ($aff) {
            print "\nAffordability check\n";
            printf "Monthly income:        %s\n", format_money( $aff->{monthly_income}, $currency );
            printf "EMI as %% of income:    %.2f%% (budget %.2f%% = %s)\n",
                $monthly_emi / $opt{income} * 100,
                $aff->{income_percent},
                format_money( $aff->{max_emi}, $currency );
            printf "Maximum loan at this rate/tenure: %s\n",
                format_money( $aff->{max_loan}, $currency );
        }

        _print_yearly( $years, $currency )      if $opt{yearly};
        _print_schedule( $shown_rows, $currency ) if $opt{schedule};
        printf "\nSchedule written to %s\n", $opt{csv} if defined $opt{csv};
        return 0;
    };
    if ($@) {
        return _fail($@);
    }
    return $result;
}

# Run the CLI only when executed directly, not when require()d by tests.
unless (caller) {
    exit main(@ARGV);
}

1;
