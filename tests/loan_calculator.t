#!/usr/bin/env perl
use strict;
use warnings;
use utf8;

# Tests for loan_calculator.pl. Run from the project root with:
#   prove -v tests/
# or:
#   perl tests/loan_calculator.t

use Test::More;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use JSON::PP ();

my $script = "$Bin/../loan_calculator.pl";
require $script;

# --- EMI: independently known values ---------------------------------------
# 100,000 at 12% for 1 year: r = 0.01, EMI = 100000*0.01*1.01^12/(1.01^12-1)
# = 8884.878... -> 8884.88
is( emi( 100000, 12, 12 ), 8884.88, 'EMI: 100000 at 12% for 12 months = 8884.88' );
# Classic mortgage example: 200,000 at 6% for 30 years = 1,199.10/month
is( emi( 200000, 6, 360 ), 1199.10, 'EMI: 200000 at 6% for 360 months = 1199.10' );
# 300,000 at 6.5% for 30 years = 1,896.20/month
is( emi( 300000, 6.5, 360 ), 1896.20, 'EMI: 300000 at 6.5% for 360 months = 1896.20' );
is( emi( 500000, 9.5, 60 ), 10500.93, 'EMI: 500000 at 9.5% for 60 months = 10500.93' );

# --- EMI: zero interest and validation -------------------------------------
is( emi( 12000, 0, 12 ), 1000,    'zero interest splits principal evenly' );
is( emi( 1000,  0, 3 ),  333.33,  'zero interest EMI rounds to cents' );
ok( !eval { emi( 0, 10, 12 ); 1 },    'EMI dies on zero principal' );
ok( !eval { emi( 1000, -1, 12 ); 1 }, 'EMI dies on negative rate' );
ok( !eval { emi( 1000, 10, 0 ); 1 },  'EMI dies on zero tenure' );

# --- Rounding and formatting -----------------------------------------------
is( round2(2.675),  2.68,  'round2 rounds half up despite float representation' );
is( round2(1.004),  1.00,  'round2 rounds down below half a cent' );
is( format_money( 1234567.891, '$' ),  '$1,234,567.89',  'format_money: dollar with separators' );
is( format_money( 10500.93,    'Tk' ), 'Tk 10,500.93',   'format_money: letter code gets a space' );
is( format_money( 1234.5,      'Rs' ), 'Rs 1,234.50',    'format_money: Rs code' );
is( format_money( 1234.5, "\x{20ac}" ), "\x{20ac}1,234.50", 'format_money: euro symbol attaches' );
is( format_money( -1234.5, '$' ), '-$1,234.50', 'format_money: negative amount' );
is( format_money( 0, '$' ), '$0.00', 'format_money: zero' );

# --- Amortization schedule --------------------------------------------------
my $rows = amortization_schedule(
    { principal => 100000, annual_rate => 12, months => 12 } );
is( scalar(@$rows), 12, 'schedule has one row per month' );
is( $rows->[0]{interest},  1000,    'first month interest is 1% of 100000' );
is( $rows->[0]{principal}, 7884.88, 'first month principal portion' );
is( $rows->[0]{balance},   92115.12, 'balance after first payment' );
is( $rows->[-1]{balance},  0,       'final balance is exactly zero' );
is( $rows->[-1]{payment},  8884.85, 'final payment is adjusted for rounding' );

my $totals = schedule_totals($rows);
is( $totals->{months},          12,        'totals: months taken' );
is( $totals->{total_principal}, 100000,    'principal portions sum to the loan amount' );
is( $totals->{total_interest},  6618.53,   'total interest for the known example' );
is( $totals->{total_payments},  106618.53, 'total payments = principal + interest' );

my $zero_rows = amortization_schedule(
    { principal => 1000, annual_rate => 0, months => 3 } );
is( $zero_rows->[-1]{balance}, 0,      'zero-interest schedule ends at zero' );
is( $zero_rows->[-1]{payment}, 333.34, 'zero-interest final payment absorbs rounding' );
is( schedule_totals($zero_rows)->{total_interest}, 0, 'zero-interest loan has no interest' );

# --- Yearly summary ---------------------------------------------------------
my $rows5 = amortization_schedule(
    { principal => 500000, annual_rate => 9.5, months => 60 } );
my $years = yearly_summary($rows5);
is( scalar(@$years), 5, 'yearly summary has one row per year' );
is( $years->[-1]{balance}, 0, 'yearly summary ends at zero balance' );
my $year_interest = 0;
$year_interest += $_->{interest} for @$years;
is( round2($year_interest), schedule_totals($rows5)->{total_interest},
    'yearly interest sums to total interest' );
ok( $years->[0]{interest} > $years->[-1]{interest},
    'interest portion shrinks over the years' );

# --- Extra payments ---------------------------------------------------------
my $baseline = schedule_totals($rows5);
my $extra_rows = amortization_schedule( {
    principal => 500000, annual_rate => 9.5, months => 60,
    extra_monthly => 5000, lump_sum => 50000, lump_month => 12,
} );
my $extra = schedule_totals($extra_rows);
is( $extra->{months}, 34, 'extra payments shorten 60 months to 34' );
is( $baseline->{months} - $extra->{months}, 26, 'months saved reported correctly' );
is( round2( $baseline->{total_interest} - $extra->{total_interest} ), 60815.63,
    'interest saved for extra monthly + lump sum example' );
is( $extra_rows->[-1]{balance}, 0, 'extra-payment schedule still ends at zero' );
is( $extra->{total_principal}, 500000, 'extra payments still repay exactly the principal' );

my $lump_only = amortization_schedule( {
    principal => 500000, annual_rate => 9.5, months => 60,
    lump_sum => 100000, lump_month => 6,
} );
is( $lump_only->[5]{extra}, 100000, 'lump sum is applied in the chosen month' );
ok( schedule_totals($lump_only)->{total_interest} < $baseline->{total_interest},
    'lump sum alone reduces total interest' );
ok( !eval {
        amortization_schedule( { principal => 1000, annual_rate => 10, months => 12,
                                 lump_sum => 100 } ); 1 },
    'lump sum without a month dies' );
ok( !eval {
        amortization_schedule( { principal => 1000, annual_rate => 10, months => 12,
                                 lump_sum => 100, lump_month => 13 } ); 1 },
    'lump-sum month beyond tenure dies' );

# --- Dates ------------------------------------------------------------------
is( add_months( '2027-01-01', 11 ), '2027-12-01', 'add_months within a year' );
is( add_months( '2027-01-01', 12 ), '2028-01-01', 'add_months across years' );
is( add_months( '2026-01-31', 1 ),  '2026-02-28', 'add_months clamps to month end' );
is( add_months( '2028-01-31', 1 ),  '2028-02-29', 'add_months handles leap years' );
ok( !eval { parse_date('2026-02-30'); 1 }, 'parse_date rejects February 30' );
ok( !eval { parse_date('01/01/2027'); 1 }, 'parse_date rejects non-ISO format' );
my $dated = amortization_schedule( {
    principal => 100000, annual_rate => 12, months => 12,
    start_date => '2027-01-01',
} );
is( $dated->[0]{date},  '2027-01-01', 'schedule first payment date is the start date' );
is( $dated->[-1]{date}, '2027-12-01', 'schedule payoff date is start + months - 1' );

# --- Compare mode -----------------------------------------------------------
my $offer = parse_compare_offer('Bank A:500000:9.5:5');
is( $offer->{name},   'Bank A', 'compare parse: name' );
is( $offer->{months}, 60,       'compare parse: bare tenure means years' );
my $offer2 = parse_compare_offer('Bank C:500000:9:60m:1');
is( $offer2->{months},      60, 'compare parse: m suffix means months' );
is( $offer2->{fee_percent}, 1,  'compare parse: fee percent' );
is( parse_compare_offer('X:1000:0:2y')->{months}, 24, 'compare parse: y suffix means years' );
ok( !eval { parse_compare_offer('Bank A:500000:9.5'); 1 },
    'compare parse dies on missing fields' );
ok( !eval { parse_compare_offer('Bank A:-5:9.5:5'); 1 },
    'compare parse dies on bad principal' );

my $ranked = compare_offers( [
    parse_compare_offer('Bank A:500000:9.5:5'),
    parse_compare_offer('Bank B:500000:10:4'),
    parse_compare_offer('Bank C:500000:9:60m:1'),
] );
is( $ranked->[0]{name}, 'Bank B', 'compare ranks cheapest total cost first' );
is( $ranked->[0]{rank}, 1,        'compare assigns rank 1 to the winner' );
is( $ranked->[0]{total_cost}, 608702.04, 'compare total cost for the winning offer' );
is( $ranked->[1]{name}, 'Bank C', 'lower rate with 1% fee beats higher rate, same tenure' );
is( $ranked->[1]{fee}, 5000, 'compare fee is percent of principal' );
ok( $ranked->[0]{emi} > $ranked->[2]{emi},
    'cheapest overall can still have the highest EMI (shorter tenure)' );

# --- Affordability (reverse calculation) ------------------------------------
my $aff = affordability( 100000, 40, 12, 12 );
is( $aff->{max_emi},  40000,     'affordability: max EMI is 40% of income' );
is( $aff->{max_loan}, 450203.09, 'affordability: max loan for the known example' );
ok( emi( $aff->{max_loan}, 12, 12 ) <= $aff->{max_emi},
    'EMI of the max loan does not exceed the budget' );
ok( abs( emi( $aff->{max_loan}, 12, 12 ) - $aff->{max_emi} ) < 1,
    'EMI of the max loan is within a cent-scale distance of the budget' );
is( affordability( 50000, 50, 0, 10 )->{max_loan}, 250000,
    'affordability at 0% is simply max EMI x months' );
ok( abs( max_loan_for_emi( 8884.88, 12, 12 ) - 100000 ) < 1,
    'max_loan_for_emi inverts the known EMI example' );
ok( !eval { affordability( 0, 40, 10, 12 ); 1 },   'affordability dies on zero income' );
ok( !eval { affordability( 1000, 101, 10, 12 ); 1 }, 'affordability dies on percent over 100' );

# --- Effective rate including fee -------------------------------------------
my $eff_no_fee = effective_annual_rate( 500000, 0, emi( 500000, 9.5, 60 ), 60 );
ok( abs( $eff_no_fee - 9.5 ) < 0.01, 'effective rate equals nominal rate with no fee' );
my $eff_fee = effective_annual_rate( 500000, 5000, emi( 500000, 9.5, 60 ), 60 );
is( round2($eff_fee), 9.93, 'a 1% processing fee lifts 9.5% to about 9.93% effective' );

# --- CSV export -------------------------------------------------------------
my $tmpdir = tempdir( CLEANUP => 1 );
my $csv    = "$tmpdir/schedule.csv";
ok( write_csv( $csv, $rows ), 'write_csv succeeds' );
open my $fh, '<', $csv or die "cannot read $csv: $!";
my @csv_lines = <$fh>;
close $fh;
is( scalar(@csv_lines), 13, 'CSV has a header plus one line per month' );
is( $csv_lines[0], "month,date,payment,interest,principal,extra,balance\n",
    'CSV header row' );
like( $csv_lines[-1], qr/,0\.00\s*\z/, 'CSV final balance is 0.00' );

# --- CLI smoke tests --------------------------------------------------------
sub shell_quote {
    my ($s) = @_;
    $s =~ s/'/'\\''/g;
    return "'$s'";
}
sub run_cli {
    my (@args) = @_;
    my $cmd = join ' ', shell_quote($^X), shell_quote($script),
        map { shell_quote($_) } @args;
    my $out  = qx($cmd 2>&1);
    my $exit = $? >> 8;
    return ( $out, $exit );
}

my ( $out, $exit ) = run_cli( '--principal', '100000', '--rate', '12', '--months', '12' );
is( $exit, 0, 'CLI basic run exits 0' );
like( $out, qr/Monthly EMI:\s+\$8,884\.88/, 'CLI prints the known EMI' );
like( $out, qr/Total interest:\s+\$6,618\.53/, 'CLI prints total interest' );

( $out, $exit ) = run_cli( '--principal', '100000', '--rate', '12',
    '--months', '12', '--json' );
is( $exit, 0, 'CLI JSON run exits 0' );
my $data = JSON::PP->new->decode($out);
is( $data->{monthly_emi},    8884.88,  'JSON monthly_emi' );
is( $data->{total_interest}, 6618.53,  'JSON total_interest' );
is( $data->{total_payable},  106618.53, 'JSON total_payable' );

( $out, $exit ) = run_cli( '--price', '600000', '--down-payment', '100000',
    '--rate', '9.5', '--years', '5' );
like( $out, qr/Loan amount:\s+\$500,000\.00/, 'CLI down payment reduces the loan amount' );
like( $out, qr/Monthly EMI:\s+\$10,500\.93/,  'CLI EMI after down payment' );

( $out, $exit ) = run_cli( '--principal', '12000', '--rate', '0', '--years', '1' );
like( $out, qr/Monthly EMI:\s+\$1,000\.00/, 'CLI handles 0% interest' );

( $out, $exit ) = run_cli( '--principal', '500000', '--rate', '9.5', '--years', '1',
    '--months', '6', '--currency', 'Tk' );
like( $out, qr/Tenure:\s+18 months/, 'CLI combines --years and --months' );
like( $out, qr/Tk [\d,]+\.\d{2}/,    'CLI honours the currency option' );

( $out, $exit ) = run_cli( '--principal', '500000', '--rate', '9.5', '--years', '5',
    '--extra-monthly', '5000', '--lump-sum', '50000', '--lump-month', '12',
    '--start-date', '2027-01-01' );
like( $out, qr/26 months sooner/,        'CLI reports months saved by extra payments' );
like( $out, qr/Interest saved:\s+\$60,815\.63/, 'CLI reports interest saved' );
like( $out, qr/Payoff date:\s+2031-12-01/,      'CLI reports baseline payoff date' );

( $out, $exit ) = run_cli( '--compare', 'Bank A:500000:9.5:5',
    '--compare', 'Bank B:500000:10:4', '--json' );
$data = JSON::PP->new->decode($out);
is( $data->{offers}[0]{name}, 'Bank B', 'CLI compare JSON ranks cheapest first' );

( $out, $exit ) = run_cli( '--income', '80000', '--income-percent', '40',
    '--rate', '9.5', '--years', '5' );
like( $out, qr/Maximum monthly EMI:\s+\$32,000\.00/, 'CLI affordability max EMI' );
like( $out, qr/Maximum loan amount:\s+\$1,523,674\.47/, 'CLI affordability max loan' );

my $cli_csv = "$tmpdir/cli_schedule.csv";
( $out, $exit ) = run_cli( '--principal', '100000', '--rate', '12',
    '--months', '12', '--schedule', '--yearly', '--csv', $cli_csv );
is( $exit, 0, 'CLI schedule/yearly/csv run exits 0' );
like( $out, qr/Amortization schedule/, 'CLI prints the schedule heading' );
like( $out, qr/Yearly summary/,        'CLI prints the yearly summary heading' );
ok( -s $cli_csv, 'CLI wrote the CSV file' );

( $out, $exit ) = run_cli('--help');
is( $exit, 0, 'CLI --help exits 0' );
like( $out, qr/EXAMPLES/, 'CLI --help includes examples' );

( $out, $exit ) = run_cli( '--principal', '100000', '--months', '12' );
is( $exit, 2, 'CLI missing --rate exits 2' );
like( $out, qr/Error: --rate is required/, 'CLI missing --rate explains the problem' );

( $out, $exit ) = run_cli( '--principal', '100000', '--rate', '12',
    '--months', '12', '--start-date', '2027-02-30' );
is( $exit, 2, 'CLI invalid start date exits 2' );

( $out, $exit ) = run_cli( '--principal', '-100', '--rate', '12', '--months', '12' );
is( $exit, 2, 'CLI negative principal exits 2' );

done_testing();
