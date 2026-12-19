# Loan Calculator — EMI Calculator, Mortgage Calculator & Amortization Schedule (Perl)

A free, open-source **loan calculator** and **EMI calculator** written in Perl 5 with zero dependencies. Calculate your **monthly payment (EMI)**, **total interest**, and **total payable** for a home loan, car loan, personal loan, or mortgage; print a full month-by-month **amortization schedule** or yearly summary; export the schedule to **CSV** or get **JSON** output; simulate **extra payments** and lump sums to see how many months and how much interest you save; **compare loan offers** from different banks ranked by total cost; and check **loan affordability** — the maximum EMI and maximum loan amount for your monthly income. It runs anywhere Perl 5 runs, with core modules only and nothing to install.

## Features

- **Monthly EMI / payment** from principal, annual interest rate, and tenure in years and/or months (0% interest supported)
- **Down payment** support: give `--price` and `--down-payment`, the loan amount is the difference
- **Processing fee** as a percentage and/or flat amount, included in the total payable, with an approximate **effective annual rate including the fee**
- **Currency option**: `$` by default, or any marker such as `Tk`, `Rs`, or `€`
- **Payoff date** from an optional first-payment `--start-date`
- **Full amortization schedule** (month, date, payment, interest, principal, balance) and a **yearly summary**
- **CSV export** of the schedule and **JSON output** for scripting
- **Extra-payment simulation**: extra amount every month and/or a one-time lump sum in a chosen month, reporting months saved and interest saved versus the baseline loan
- **Compare mode**: rank 2 or more loan offers by total cost (payments + fee), showing EMI, fee, total interest, and total cost per offer
- **Affordability (reverse calculation)**: from monthly income and an EMI budget percentage, the maximum EMI and maximum loan amount for a given rate and tenure; with a loan given too, it also shows the EMI as a percentage of income
- Correct cent-level rounding: interest and balances are rounded each month and the final payment is adjusted so the balance ends at exactly 0
- Friendly validation errors, `--help` with examples, exit code `0` on success and `2` on bad input

## Requirements / Setup

- Perl 5 (any reasonably recent version; developed and tested on Perl 5.38)
- **No CPAN modules to install** — only core modules are used (`Getopt::Long`, `JSON::PP`, `POSIX`)

Just clone or download the project and run it:

```bash
git clone <this-repository-url>
cd loan-calculator
perl loan_calculator.pl --help
```

Optionally make it executable: `chmod +x loan_calculator.pl`, then `./loan_calculator.pl ...`.

## Usage

### Basic EMI calculation

```bash
perl loan_calculator.pl --principal 500000 --rate 9.5 --years 5
```

```text
Loan calculator
Loan amount:           $500,000.00
Annual interest rate:  9.50%
Tenure:                60 months (5.00 years)
Monthly EMI:           $10,500.93
Total interest:        $130,055.82
Total of payments:     $630,055.82
Total payable:         $630,055.82
```

Tenure can be `--years`, `--months`, or both combined (`--years 1 --months 6` = 18 months). A 0% loan works too: `--principal 12000 --rate 0 --years 1` gives an EMI of $1,000.00.

### Price, down payment, processing fee, currency, payoff date, yearly summary

```bash
perl loan_calculator.pl --price 6000000 --down-payment 1200000 \
    --rate 8.5 --years 20 --fee-percent 0.5 --currency Tk \
    --start-date 2027-01-01 --yearly
```

```text
Loan calculator
Price:                 Tk 6,000,000.00
Down payment:          Tk 1,200,000.00
Loan amount:           Tk 4,800,000.00
Annual interest rate:  8.50%
Tenure:                240 months (20.00 years)
Monthly EMI:           Tk 41,655.52
Total interest:        Tk 5,197,321.80
Total of payments:     Tk 9,997,321.80
Processing fee:        Tk 24,000.00
Effective annual rate incl. fee: 8.57% (approx.)
Total payable:         Tk 10,021,321.80
Payoff date:           2046-12-01

Yearly summary
  Year        Payments       Interest      Principal        Balance
     1   Tk 499,866.24  Tk 404,335.18   Tk 95,531.06 Tk 4,704,468.94
     2   Tk 499,866.24  Tk 395,891.09  Tk 103,975.15 Tk 4,600,493.79
     ...
```

`--fee AMOUNT` adds a flat fee on top of (or instead of) `--fee-percent`. `--start-date` is the date of the **first** payment; the payoff date is the date of the last one.

### Amortization schedule and CSV export

```bash
perl loan_calculator.pl --principal 100000 --rate 12 --months 12 \
    --schedule --csv schedule.csv
```

```text
Amortization schedule
 Month         Payment       Interest      Principal        Balance
     1       $8,884.88      $1,000.00      $7,884.88     $92,115.12
     2       $8,884.88        $921.15      $7,963.73     $84,151.39
     ...
    12       $8,884.85         $87.97      $8,796.88          $0.00
```

The CSV file has the columns `month,date,payment,interest,principal,extra,balance`, ready to open in a spreadsheet.

### Extra payments: how much do you save?

```bash
perl loan_calculator.pl --principal 500000 --rate 9.5 --years 5 \
    --extra-monthly 5000 --lump-sum 50000 --lump-month 12 \
    --start-date 2027-01-01
```

```text
...
Monthly EMI:           $10,500.93
Total interest:        $130,055.82
...
Payoff date:           2031-12-01

With extra payments ($5,000.00/month + lump sum $50,000.00 in month 12):
Payoff in:             34 months (26 months sooner)
Total interest:        $69,240.19
Interest saved:        $60,815.63
Total payable:         $569,240.19
Payoff date:           2029-10-01
```

Extra amounts go straight to principal, so the loan ends earlier and less interest accrues. When extra payments are given, `--schedule` / `--csv` show the extra-payment schedule.

### Compare loan offers

Repeat `--compare` for each offer. Syntax: `"Name:principal:rate:tenure[:fee_percent]"` — tenure is in years, or use a suffix (`5y`, `60m`).

```bash
perl loan_calculator.pl --compare "Bank A:500000:9.5:5" \
    --compare "Bank B:500000:10:4" --compare "Bank C:500000:9:60m:1"
```

```text
Loan offer comparison (ranked by total cost, cheapest first)
...
Rank  Offer             Principal  Rate%   Months    Monthly EMI            Fee Total interest     Total cost
   1  Bank B           $500,000.00  10.00       48     $12,681.29          $0.00    $108,702.04    $608,702.04
   2  Bank C           $500,000.00   9.00       60     $10,379.18      $5,000.00    $122,750.59    $627,750.59
   3  Bank A           $500,000.00   9.50       60     $10,500.93          $0.00    $130,055.82    $630,055.82

Cheapest overall: Bank B (total cost $608,702.04, EMI $12,681.29/month)
That saves $21,353.78 versus the most expensive offer (Bank A).
```

Offers are ranked by **total cost** (all payments + processing fee). Note that a shorter tenure usually costs less overall but has a higher monthly EMI — compare offers with the same loan amount, and weigh total cost against the monthly payment you can afford.

### Affordability: how much loan can you afford?

```bash
perl loan_calculator.pl --income 80000 --income-percent 40 \
    --rate 9.5 --years 5
```

```text
Loan affordability
Monthly income:        $80,000.00
EMI budget:            40.00% of income
Maximum monthly EMI:   $32,000.00
Interest rate / tenure: 9.5% per year for 60 months
Maximum loan amount:   $1,523,674.47
```

`--income-percent` defaults to 40. If you also give a loan (`--principal ...`), the tool additionally reports that loan's EMI as a percentage of your income.

### JSON output

```bash
perl loan_calculator.pl --principal 100000 --rate 12 --months 12 --json
```

```json
{
   "annual_rate" : 12,
   "currency" : "$",
   "mode" : "loan",
   "monthly_emi" : 8884.88,
   "months" : 12,
   "payoff_date" : null,
   "principal" : 100000,
   "processing_fee" : 0,
   "total_interest" : 6618.53,
   "total_payable" : 106618.53,
   "total_payments" : 106618.53
}
```

JSON works in compare and affordability modes too, and `--json --schedule` embeds the full schedule. See [`examples/usage.txt`](examples/usage.txt) for more copy-paste commands.

## How the math works

For principal `P`, monthly rate `r = annual_rate_percent / 1200`, and tenure `n` months, the equated monthly installment is:

```text
EMI = P * r * (1 + r)^n / ((1 + r)^n - 1)
```

For a 0% loan, `EMI = P / n`. Each month, interest is charged on the remaining balance (`interest = balance * r`), the rest of the payment reduces the principal, and any extra payment reduces it further. Interest and balances are rounded to cents every month; the final payment is adjusted by a few cents so the closing balance is exactly 0.

Affordability uses the inverse formula — the present value of a stream of equal payments:

```text
max_loan = max_EMI * ((1 + r)^n - 1) / (r * (1 + r)^n)
```

The effective rate including the processing fee is the rate at which the present value of the EMI stream equals the net amount received (principal − fee), found by bisection; it is an approximation that assumes the fee is paid up front.

Assumptions: fixed interest rate, monthly payments, interest compounded monthly on the outstanding balance. Taxes, insurance, and other charges are not included.

## Running tests

The test suite (Test::More, a core module) covers known EMI values, zero interest, amortization sums, extra-payment savings, compare ranking, affordability, formatting, dates, CSV export, and CLI smoke tests:

```bash
prove -v tests/
# or
perl tests/loan_calculator.t
```

## Keywords

loan calculator, EMI calculator, mortgage calculator, monthly payment calculator, amortization schedule, loan repayment calculator, home loan calculator, car loan calculator, personal loan calculator, extra payment calculator, loan comparison, compare loan offers, loan affordability calculator, how much loan can I afford, total interest calculator, payoff date calculator, perl, perl5, cli, command line tool, finance, personal finance, budgeting, csv export, json output, no dependencies

## License

MIT License — see [LICENSE](LICENSE). Copyright (c) 2026 Abdullah Tools.
