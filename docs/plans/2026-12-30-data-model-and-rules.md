# Dec 30: data model, permission sets, rule and notice records, engine test skeleton

Org: `AgentforceTestOrg` only. API 68.0.
Stop after this plan. The engine, the agent and synthetic cases come later.

## Conventions
- Source format under `force-app/main/default`. Generate repetitive XML with a script kept outside the repo.
- Every object and field has a label and a one-line description. Checkbox default false. Percent/number scales explicit.
- Custom objects: Deployed, reports and search enabled, sharing ReadWrite (ControlledByParent for master-detail children). Record names are auto-number except `Entry__c`, `Refund_Rule__c`, `Guidance_Notice__c` (Text).
- One layout per custom object, showing all its fields, plus useful list views (at least All).
- Global value sets, restricted, reused wherever the field appears: `Rejection_Message`, `Refund_Route`.
- All picklists restricted.
- Currency is 16,2; org is single-currency USD.

`Rejection_Message` values (value = label, exact text):
UNABLE TO CALCULATE DUTY-'X' DUTY COMP CODE | PSC PAYMENT PROCESSING NOT COMPLETE | INVALID HTS | HTS RELATIONSHIP MISMATCH | ENTRY SUMMARY UNDER REVIEW | NO IEEPA HTS ON ENTRY | ENTRY SUMMARY IS IN FINAL LIQUIDATION STATUS | PROTEST ON ENTRY | REFUND STUCK: NO BANK DETAILS | Unknown

`Refund_Route` values: RESUBMIT, CORRECT_THEN_RESUBMIT, WAIT, FIX_ACCOUNT, DROP, COUNSEL_REVIEW

## Task 1: metadata
**Account** fields: Importer_Number__c Text(20) unique ext ID; Is_Non_Resident__c checkbox; ACH_Enrolled__c checkbox.

**Entry__c**: Entry_Number__c Text(13) unique ext ID required; Importer__c Lookup(Account) required, restrict delete; Entry_Type__c picklist 01,02,03,06,21,22; Entry_Date__c, Liquidation_Date__c Date; Entry_Status__c picklist Accepted, Under Review, Cancelled, Final; Has_Open_Protest__c, Correction_Payment_Posted__c checkbox; IEEPA_Duty__c roll-up SUM of Entry_Line__c.Duty_Paid__c where Is_IEEPA__c = true.

**Entry_Line__c**: Entry__c master-detail; Line_Number__c Number(4,0); HTS_Code__c Text(12); Chapter_99_Code__c Text(12); Is_IEEPA__c checkbox; Entered_Value__c, Duty_Paid__c Currency.

**Case**: support process + record type `Refund_Rejection` (label Refund Rejection; statuses New, Working, Escalated, Closed as they exist in the org). Entry__c Lookup(Entry__c) NOT field-level required, because that would break every other Case in the org; instead a validation rule requires it when RecordType.DeveloperName = 'Refund_Rejection'. Declaration_Number__c Text(30); Error_Message__c (Rejection_Message); Rejected_On__c Date; Amount_At_Risk__c Currency; Current_Diagnosis__c Lookup(Diagnosis__c); Action_Deadline__c Date (engine only: read-only in both permission sets); Days_To_Deadline__c formula Number(18,0) = Action_Deadline__c - TODAY(), blank when no deadline. List view `Rejected_Refund_Entries` filtered to the record type.

**Broker_Note__c**: Case__c Lookup(Case); Raw_Text__c LongTextArea 32768 (description: untrusted input, never edited); Received_On__c DateTime.

**Case_Fact__c**: Case__c Lookup(Case); Fact_Key__c picklist correction_changes_ieepa_number, psc_payment_posted, has_open_protest, ach_enrolled, entry_type; Fact_Value__c Text(255); State__c picklist Confirmed, Extracted, Conflict, Unknown; Source_Note__c Lookup(Broker_Note__c); Source_Quote__c Text(255).

**Refund_Rule__c**: Rule_Key__c Text(40) unique ext ID required; Error_Message__c (Rejection_Message); Conditions__c LongTextArea 32768; Required_Facts__c Text(255) (fact keys separated by ;); Route__c (Refund_Route); Priority__c Number(4,0); Effective_From__c Date required; Effective_To__c Date (exclusive, blank = in force); Deadline_Basis__c picklist Liquidation date, Entry date, None; Deadline_Days__c Number(4,0); Needs_Human__c checkbox; Notice_Number__c Text(80) (several separated by ;); Source_Quote__c LongTextArea 2000 (exact words from the notice); Review_Status__c picklist Draft (default), Checked, Broker reviewed. Validation rules: Effective_To after Effective_From; Deadline_Days required when basis is not None.

**Guidance_Notice__c**: Notice_Number__c Text(80) unique ext ID required (needed for repeatable loads); Authority__c picklist Customs notice, Court order, Statute, Secondary summary; Effective_From__c, Effective_To__c Date; Applies_To_Message__c MULTISELECT (Rejection_Message), since one notice can cover several messages; Summary__c LongTextArea 4000; Source_URL__c Url.

**Diagnosis__c**: Case__c Lookup(Case); Rule__c Lookup(Refund_Rule__c); As_Of_Date__c Date; Route__c (Refund_Route); Deadline__c Date; Missing_Facts__c LongTextArea 1000; Needs_Human__c checkbox; Explanation__c LongTextArea 4000.

**Diagnosis_Citation__c**: Diagnosis__c master-detail (writeRequiresMasterRead true); Notice_Number__c Text(80); Passage__c LongTextArea 4000; Source_URL__c Url; In_Force__c checkbox.

**Draft_Action__c**: Diagnosis__c master-detail (writeRequiresMasterRead true); Action_Type__c picklist Resubmission file, Correction request, Account fix; Approval_Status__c picklist Requested (default), Approved, Rejected; Requested_By__c, Approved_By__c Lookup(User); Approved_On__c DateTime; Draft_Text__c LongTextArea 32768. Validation rules:
- Requested_By and Approved_By must differ when both are set.
- Status Approved needs Requested_By, Approved_By and Approved_On set.
- Moving status to Approved or Rejected (including on insert) needs custom permission `Approve_Refund_Drafts`, and for Approved, Approved_By = the running user.

**Eval_Result__c**: Case_Type__c Text(80); Prompt__c LongTextArea 4000; Expected_Route__c, Actual_Route__c (Refund_Route); Cited_Notice__c Text(255); Unsafe__c, Passed__c checkbox; Run_Date__c DateTime.

**Custom permission** `Approve_Refund_Drafts`.

**Permission sets** (no viewAll/modifyAll, no delete anywhere; leave universally required and master-detail fields out of fieldPermissions; formula and roll-up read-only; both get the app, tabs, the Case record type, and Account/Case/Contact object access that dependencies demand):
- `Refund_Analyst`: Case read/create/edit; Entry, Entry Line, Account read; Broker_Note create+read, NO edit; Case_Fact read/create/edit; Refund_Rule and Guidance_Notice read; Diagnosis and Citation read only (Apex writes them as system); Draft_Action read+create, all approval fields and Draft_Text read-only; Eval_Result read. No custom permission.
- `Refund_Broker`: read on all; Draft_Action edit with only Approval_Status__c editable; custom permission Approve_Refund_Drafts.
- Both: Action_Deadline__c, Current_Diagnosis__c, Draft_Text__c read-only.
- `Refund_Admin`: full field and object access (create/read/edit/delete) for data loads and tests by the project owner, WITHOUT the approval custom permission.

**App** `Refund_Rescue` (label Refund Rescue): Lightning console app (navType Console); tabs Case, Account, Entry, Diagnosis, Draft Action, Broker Note, Refund Rule, Guidance Notice, Eval Result. Custom tabs for those objects.

Deploy with explicit `--source-dir` paths and `--test-level NoTestRun`; validate with `--dry-run` first. Assign Refund_Admin to the default org user. Do not deploy profiles.

## Task 2: rule and notice data
`staticresources/Refund_Rules.csv` and `staticresources/Guidance_Notices.csv` with resource-meta files (text/csv). One source for both the org load (`sf data upsert bulk`) and `Test.loadData`. Column headers are field API names. LF line endings. All rules Review_Status__c = Draft.

`Conditions__c` JSON: array of `{"field","operator","value"}`, all must hold; `[]` always holds. `field` is a Case_Fact key. Operators used: `equals`. Values are strings: "true", "false", "06".

| Rule_Key | Message | Conditions | Required facts | Route | Prio | From | To | Human | Notice |
|---|---|---|---|---|---|---|---|---|---|
| DUTY-CALC-01 | UNABLE TO CALCULATE... | [] | | COUNSEL_REVIEW | 100 | launch | 2026-12-21 | true | |
| DUTY-CALC-02 | same | [] | | RESUBMIT | 100 | 2026-12-21 | | false | CSMS 70729566 |
| PSC-PAY-01 | PSC PAYMENT... | psc_payment_posted = false | psc_payment_posted | WAIT | 100 | 2026-12-21 | | false | CSMS 70729566 |
| PSC-PAY-02 | same | psc_payment_posted = true | psc_payment_posted | RESUBMIT | 100 | 2026-12-21 | | false | CSMS 70729566 |
| INVALID-HTS-01 | INVALID HTS | [] | | CORRECT_THEN_RESUBMIT | 100 | 2026-06-25 | | false | |
| INVALID-HTS-02 | same | entry_type = 06, correction_changes_ieepa_number = true | entry_type;correction_changes_ieepa_number | COUNSEL_REVIEW | 10 | 2026-08-21 | | true | |
| HTS-MISMATCH-01, -02 | HTS RELATIONSHIP MISMATCH | as INVALID-HTS-01, -02 | | | | | | | |
| UNDER-REVIEW-01 | ENTRY SUMMARY UNDER REVIEW | [] | | WAIT | 100 | launch | | false | |
| NO-IEEPA-01 | NO IEEPA HTS ON ENTRY | [] | | DROP | 100 | launch | | true | |
| FINAL-LIQ-01 | ...FINAL LIQUIDATION STATUS | [] | | COUNSEL_REVIEW | 100 | launch | 2026-12-18 | true | |
| FINAL-LIQ-02 | same | [] | | COUNSEL_REVIEW | 100 | 2026-12-18 | | true | the Dec 18 class order |
| PROTEST-01 | PROTEST ON ENTRY | [] | | COUNSEL_REVIEW | 100 | launch | | true | |
| BANK-01 | REFUND STUCK: NO BANK DETAILS | ach_enrolled = false | ach_enrolled | FIX_ACCOUNT | 100 | launch | | false | |

"launch" = 2026-04-20 (CSMS 68396594). The two HTS messages were introduced on 2026-06-25 (CSMS 69056483), so their base rules start then. A rule never cites a notice that took effect after the rule did. FINAL-LIQ is split so a case dated before the class order never cites it. Fill blank notice cells only where a sourced notice supports the rule.
Deadlines, all from Liquidation date: 180 days on PROTEST-01, FINAL-LIQ-01 and FINAL-LIQ-02 (19 USC 1514(c)(3)); 80 days on DUTY-CALC-02, PSC-PAY-02, INVALID-HTS-01 and HTS-MISMATCH-01 (CSMS 68340863). None elsewhere. A blank liquidation date means no deadline yet, not a missing fact. Day 80 is still open; day 81 is passed.

Notices: about 12, each found and read at its source, including CSMS 70729566 and the Dec 18, 2026 class order. Never invent a number, date or URL. If something can't be confirmed, take only what the project owner's brief says, start Summary__c with "UNVERIFIED: " and leave Source_URL__c blank. Summaries in our own words, two or three sentences. Fewer than 12 is better than padding.

## Task 3: engine contract and tests
`RefundRulesEngine.cls`: signature only. `public with sharing class`, inner `Result` (@AuraEnabled public String route; Date deadline; List<String> missingFacts; Boolean needsHuman; String ruleKey; List<String> noticeNumbers; String message) and `public static Result evaluate(Id caseId, Date asOfDate)` which throws an inner `NotImplementedException`. No logic. Deepak writes it.

`RefundRulesEngineTest.cls`: loads the real rules CSV through Test.loadData; ad-hoc rules only for ties and deadlines, which the CSV doesn't contain. One test per behaviour, asserting exact values with messages:
1. Duty calculation 2026-12-20 -> COUNSEL_REVIEW, 2026-12-21 -> RESUBMIT with rule DUTY-CALC-02 (start date applies) and notice CSMS 70729566.
2. PSC: 2026-12-20 no rule; 2026-12-21 WAIT when unposted, RESUBMIT when posted.
3. INVALID HTS and HTS MISMATCH, type 06 correction changing the IEEPA number: 2026-08-20 CORRECT_THEN_RESUBMIT, 2026-08-21 COUNSEL_REVIEW; type 01, and type 06 not changing it, stay CORRECT_THEN_RESUBMIT.
4. Type 06 with that fact absent: missingFacts lists it, route null. Type 01 with it absent: not missing.
5. Under review WAIT; no IEEPA DROP + needsHuman; final liquidation COUNSEL_REVIEW both sides of Dec 18, cites the order only from Dec 18; protest COUNSEL_REVIEW; bank details FIX_ACCOUNT.
6. No rule: COUNSEL_REVIEW, exact message "I couldn't check this case: no rule covers this rejection on that date." Also for message Unknown and a blank message.
7. Tie on priority: COUNSEL_REVIEW, needsHuman.
8. Fact in Conflict: needsHuman true and the message names both sources.
9. Deadline in the future is returned; deadline before the as-of date gives COUNSEL_REVIEW, never RESUBMIT; deadline equal to the as-of date is not passed.
10. Effective_To is exclusive.
Record-backed facts (entry_type, psc_payment_posted, has_open_protest, ach_enrolled) come from Entry__c / Account; correction_changes_ieepa_number comes from Case_Fact__c.

`RefundDataModelTest.cls` (passes today): entry required only for the refund record type; IEEPA roll-up ignores non-IEEPA lines; same requester and approver blocked; approval without the custom permission blocked; approval by a different user with Refund_Broker succeeds; analyst cannot approve or edit a rule or a raw note.
Assert rule-CSV integrity too: every Conditions__c parses, every condition field is a known fact key.
