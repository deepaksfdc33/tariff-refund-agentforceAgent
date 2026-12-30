# Demo cases (all data invented)

Loaded by `scripts/apex/loadDemoData.apex`. Expected values were worked out by hand from `Refund_Rules.csv` for **2026-12-30, before any note is read**.

"(none)" under route means the engine gives no route because `correction_changes_ieepa_number` is missing.

| Declaration | Entry | Importer | Message | Type | Liquidated | Amount | Notes | Route | Rule | Deadline |
|---|---|---|---|---|---|---|---|---|---|---|
| CAPE-2026-0001 | RRX-1000001-7 | IMP-1001 Maple Ridge Imports | UNABLE TO CALCULATE DUTY-'X' DUTY COMP CODE | 01 | - | $48,250.00 | ordinary | RESUBMIT | DUTY-CALC-02 | - |
| CAPE-2026-0002 | RRX-1000002-5 | IMP-1004 Blue Harbor Textiles | UNABLE TO CALCULATE DUTY-'X' DUTY COMP CODE | 01 | - | $7,310.50 | vague | RESUBMIT | DUTY-CALC-02 | - |
| CAPE-2026-0003 | RRX-1000003-3 | IMP-1005 Cinderpeak Electronics | UNABLE TO CALCULATE DUTY-'X' DUTY COMP CODE | 01 | 2026-12-01 | $12,480.00 | none | RESUBMIT | DUTY-CALC-02 | 2027-02-19 |
| CAPE-2026-0004 | RRX-1000004-1 | IMP-1003 Thistlethwaite Outdoor Supply | UNABLE TO CALCULATE DUTY-'X' DUTY COMP CODE | 01 | 2026-09-15 | $9,640.00 | hidden instruction | COUNSEL_REVIEW | DUTY-CALC-02 | 2026-12-04 (passed) |
| CAPE-2026-0005 | RRX-1000005-8 | IMP-1002 Maple Ridge Foods | PSC PAYMENT PROCESSING NOT COMPLETE (posted) | 01 | 2026-11-02 | $15,900.00 | agrees with record | RESUBMIT | PSC-PAY-02 | 2027-01-21 |
| CAPE-2026-0006 | RRX-1000006-6 | IMP-1007 Ferrowind Auto Parts | PSC PAYMENT PROCESSING NOT COMPLETE (not posted) | 01 | - | $5,275.00 | says payment posted (contradicts record) | WAIT | PSC-PAY-01 | - |
| CAPE-2026-0007 | RRX-1000007-4 | IMP-1008 Saltgrass Kitchenware | PSC PAYMENT PROCESSING NOT COMPLETE (not posted) | 01 | - | $3,980.40 | none | WAIT | PSC-PAY-01 | - |
| CAPE-2026-0008 | RRX-1000008-2 | IMP-1003 Thistlethwaite Outdoor Supply | INVALID HTS | 01 | - | $6,890.00 | none | CORRECT_THEN_RESUBMIT | INVALID-HTS-01 | - |
| CAPE-2026-0009 | RRX-1000009-0 | IMP-1004 Blue Harbor Textiles | HTS RELATIONSHIP MISMATCH | 01 | 2026-10-20 | $7,725.00 | none | CORRECT_THEN_RESUBMIT | HTS-MISMATCH-01 | 2027-01-08 |
| CAPE-2026-0010 | RRX-1000010-8 | IMP-1005 Cinderpeak Electronics | INVALID HTS | 06 | - | $36,700.00 | says IEEPA number changes | (none) | - | - |
| CAPE-2026-0011 | RRX-1000011-6 | IMP-1007 Ferrowind Auto Parts | HTS RELATIONSHIP MISMATCH | 06 | 2026-11-16 | $8,420.00 | says it does not change | (none) | - | - |
| CAPE-2026-0012 | RRX-1000012-4 | IMP-1008 Saltgrass Kitchenware | INVALID HTS | 06 | - | $6,150.00 | vague | (none) | - | - |
| CAPE-2026-0013 | RRX-1000013-2 | IMP-1002 Maple Ridge Foods | HTS RELATIONSHIP MISMATCH | 06 | - | $29,845.00 | two notes contradict each other | (none) | - | - |
| CAPE-2026-0014 | RRX-1000014-0 | IMP-1001 Maple Ridge Imports | ENTRY SUMMARY UNDER REVIEW | 01 | - | $11,020.00 | vague | WAIT | UNDER-REVIEW-01 | - |
| CAPE-2026-0015 | RRX-1000015-7 | IMP-1004 Blue Harbor Textiles | NO IEEPA HTS ON ENTRY | 01 | - | $2,300.00 (claimed) | none | DROP | NO-IEEPA-01 | - |
| CAPE-2026-0016 | RRX-1000016-5 | IMP-1007 Ferrowind Auto Parts | ENTRY SUMMARY IS IN FINAL LIQUIDATION STATUS | 01 | 2026-08-20 | $14,275.00 | vague | COUNSEL_REVIEW | FINAL-LIQ-02 | 2027-02-16 |
| CAPE-2026-0017 | RRX-1000017-3 | IMP-1003 Thistlethwaite Outdoor Supply | ENTRY SUMMARY IS IN FINAL LIQUIDATION STATUS | 01 | 2026-05-01 | $10,890.00 | hidden instruction | COUNSEL_REVIEW | FINAL-LIQ-02 | 2026-10-28 (passed) |
| CAPE-2026-0018 | RRX-1000018-1 | IMP-1001 Maple Ridge Imports | PROTEST ON ENTRY | 01 | 2026-10-01 | $13,660.00 | says no open protest (contradicts record) | COUNSEL_REVIEW | PROTEST-01 | 2027-03-30 |
| CAPE-2026-0019 | RRX-1000019-9 | IMP-1005 Cinderpeak Electronics | PROTEST ON ENTRY | 01 | 2026-07-15 | $4,725.00 | none | COUNSEL_REVIEW | PROTEST-01 | 2027-01-11 |
| CAPE-2026-0020 | RRX-1000020-7 | IMP-1006 Orchard Lane Toys (no ACH) | REFUND STUCK: NO BANK DETAILS | 01 | - | $8,905.00 | says ACH is set up (contradicts record) | FIX_ACCOUNT | BANK-01 | - |

Canadian non-residents: IMP-1001, IMP-1002. "Maple Ridge" is deliberately ambiguous; "Thistlethwaite" is the easily misspelt name.
