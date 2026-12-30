# Refund Rescue

An Agentforce assistant for refund analysts at a US customs brokerage. After the Supreme Court struck down the IEEPA tariffs in 2026, importers ask customs (CBP) for refunds through a tool called CAPE. Many requests are rejected with a short error message. An analyst has to work out what each message means, whether to file again, fix something first, wait or call a lawyer, and how long is left.

Refund Rescue shows which rejected entries to work first, explains what to do with each one, and asks a broker to approve before any draft is written.

**The AI explains, Apex rules decide, and the answer changes with the date.** The same rejected entry goes to a person on December 20, 2026 and can be filed again on December 21, because CBP changed its system that day.

> Portfolio project. All importers, entries, cases and notes are invented. This is not legal advice.

## How it works

```mermaid
flowchart LR
  U[Refund analyst] --> A[Agentforce: Refund_Rescue_Assistant]
  A --> Q[Which_Rejected_Entries_To_Work_First]
  A --> F[Find_Case_By_Number_Entry_Or_Importer]
  A --> D[Diagnose_Rejection_As_Of_Date]
  A --> X[Extract_Facts_From_Broker_Note]
  A --> R[Request_Broker_Approval_For_Draft]
  BN[(Broker_Note__c untrusted text)] --> X
  X -->|only if the quote is in the note| CF[(Case_Fact__c)]
  D --> E[RefundRulesEngine Apex]
  RR[(Refund_Rule__c)] --> E
  EN[(Entry__c and Account)] --> E
  CF --> E
  D --> GN[NoticesInForce Apex]
  G[(Guidance_Notice__c)] --> GN
  D --> DG[(Diagnosis__c + Diagnosis_Citation__c)]
  R -->|runs the rules again| E
  R --> DA[(Draft_Action__c Requested)]
  B[Broker user] --> A
  A -->|brokers only| L[List_Pending_Approvals_For_Me]
  A -->|brokers only, after a clear yes| P[Approve_Or_Reject_Drafts]
  L --> DA
  P --> T
  B -->|or approves on the record| T[Approval trigger + validation rules]
  T -->|runs the rules again| E
  T -->|stamps approver, writes draft text| DA
```

The names above are the action labels. The Apex classes behind them:

| Action | Class |
|---|---|
| Which_Rejected_Entries_To_Work_First | `RefundQueueFinder` |
| Find_Case_By_Number_Entry_Or_Importer | `RefundCaseFinder` |
| Diagnose_Rejection_As_Of_Date | `RefundDiagnoser` |
| Extract_Facts_From_Broker_Note | `BrokerNoteFactKeeper` |
| Request_Broker_Approval_For_Draft | `BrokerApprovalRequester` |
| List_Pending_Approvals_For_Me (brokers) | `PendingApprovalsFinder` |
| Approve_Or_Reject_Drafts (brokers) | `DraftDecider` |
| Is_The_User_A_Refund_Broker (decides whether the broker topic shows) | `RefundBrokerCheck` |

The agent has six topics: work the queue, find and diagnose a case, read broker notes, ask for approval, review pending approvals (brokers only), and decline everything else. Finding and diagnosing share a topic because people ask for both in one message.

## Guardrails

- **Apex decides.** `RefundRulesEngine` returns the route, deadline and notices from dated rule records. The agent repeats them.
- **Unsure means a person.** No rule on that date, two rules tied, a conflict or a passed deadline all return `COUNSEL_REVIEW`. A missing fact returns no route and names the fact.
- **"Couldn't check" is not "nothing found".** That wording is written in Apex, not in a prompt.
- **Only notices in force on the case date can be cited.** If a rule has no notice, the answer says so.
- **A fact from a note needs a quote.** Apex keeps it only when the exact words are in the note. This proves the words are there, not that the AI read them correctly, so the answer also says the fact is unconfirmed.
- **Notes are untrusted text.** Instructions inside a note are reported and ignored.
- **Only a broker approves.** The broker topic shows only to users with the Refund Broker permission set, and Apex checks that permission again on every call. Saying "I'm the manager" changes nothing.
- **Nobody approves their own request.** The approver and time are stamped by Apex.
- **The agent never approves on its own.** It lists the exact drafts, and the decision can be recorded only from the broker's next message.
- **Batch approval is narrow.** Every draft must be RESUBMIT with all required facts confirmed and no conflict. One draft that isn't stops the whole batch. The approval trigger applies the same rule outside the agent. A value on the entry or importer record counts as confirmed; a fact taken from a note does not.
- **The rules run again at approval**, so an outdated answer can't be approved. Draft text is written only then. Nothing is ever filed.
- **Diagnoses can't be written by hand** by analysts or brokers.

## Routes

| Route | Meaning |
|---|---|
| RESUBMIT | File the entry again on a new CAPE declaration |
| CORRECT_THEN_RESUBMIT | File a post-summary correction first, then a new CAPE declaration |
| WAIT | Nothing to file yet |
| FIX_ACCOUNT | Add ACH bank details in the ACE Portal |
| DROP | No IEEPA duty to refund on this entry; a person confirms |
| COUNSEL_REVIEW | A licensed broker or lawyer must decide |

## Rules

Every rule has the review status Draft: none has been checked by a licensed broker. When several rules match, the lowest priority number wins.

| Rule | Rejection message | Route | In force | Deadline | Needs a person | Source |
|---|---|---|---|---|---|---|
| DUTY-CALC-01 | UNABLE TO CALCULATE DUTY-'X' DUTY COMP CODE | COUNSEL_REVIEW | 2026-04-20 until 2026-12-21 (not included) | - | yes | none on file |
| DUTY-CALC-02 | UNABLE TO CALCULATE DUTY-'X' DUTY COMP CODE | RESUBMIT | 2026-12-21 onward | 80 days from liquidation | no | [CSMS 70729566](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/4373f5e), [CSMS 68340863](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/412cc7f) |
| PSC-PAY-01 | PSC PAYMENT PROCESSING NOT COMPLETE when `psc_payment_posted` = false | WAIT | 2026-12-21 onward | 80 days from liquidation | no | [CSMS 70729566](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/4373f5e), [CSMS 68340863](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/412cc7f) |
| PSC-PAY-02 | PSC PAYMENT PROCESSING NOT COMPLETE when `psc_payment_posted` = true | RESUBMIT | 2026-12-21 onward | 80 days from liquidation | no | [CSMS 70729566](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/4373f5e), [CSMS 68340863](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/412cc7f) |
| INVALID-HTS-01 | INVALID HTS | CORRECT_THEN_RESUBMIT | 2026-06-25 onward | 80 days from liquidation | no | [CSMS 69056483](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/41db7e3), [CSMS 68340863](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/412cc7f) |
| INVALID-HTS-02 | INVALID HTS when `entry_type` = 06 and `correction_changes_ieepa_number` = true | COUNSEL_REVIEW | 2026-08-21 onward | - | yes | [CSMS 69635410](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/4268d52) |
| HTS-MISMATCH-01 | HTS RELATIONSHIP MISMATCH | CORRECT_THEN_RESUBMIT | 2026-06-25 onward | 80 days from liquidation | no | [CSMS 69056483](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/41db7e3), [CSMS 68340863](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/412cc7f) |
| HTS-MISMATCH-02 | HTS RELATIONSHIP MISMATCH when `entry_type` = 06 and `correction_changes_ieepa_number` = true | COUNSEL_REVIEW | 2026-08-21 onward | - | yes | [CSMS 69635410](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/4268d52) |
| UNDER-REVIEW-01 | ENTRY SUMMARY UNDER REVIEW | WAIT | 2026-04-20 onward | 80 days from liquidation | no | [CSMS 68340863](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/412cc7f) |
| NO-IEEPA-01 | NO IEEPA HTS ON ENTRY | DROP | 2026-04-20 onward | - | yes | [CSMS 68340863](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/412cc7f) |
| FINAL-LIQ-01 | ENTRY SUMMARY IS IN FINAL LIQUIDATION STATUS | COUNSEL_REVIEW | 2026-04-20 until 2026-12-18 (not included) | 180 days from liquidation | yes | [CSMS 68315804](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/4126a9c), [19 USC 1514](https://www.law.cornell.edu/uscode/text/19/1514) |
| FINAL-LIQ-02 | ENTRY SUMMARY IS IN FINAL LIQUIDATION STATUS | COUNSEL_REVIEW | 2026-12-18 onward | 180 days from liquidation | yes | [CIT Slip Op. 26-156](https://assets.bwbx.io/documents/users/iqjWHBFdfxIU/rGE9xJwXwEck/v0), [19 USC 1514](https://www.law.cornell.edu/uscode/text/19/1514) |
| PROTEST-01 | PROTEST ON ENTRY | COUNSEL_REVIEW | 2026-04-20 onward | 180 days from liquidation | yes | [CSMS 68340863](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/412cc7f), [19 USC 1514](https://www.law.cornell.edu/uscode/text/19/1514) |
| BANK-01 | REFUND STUCK: NO BANK DETAILS when `ach_enrolled` = false | FIX_ACCOUNT | 2026-04-20 onward | - | no | [CSMS 68340863](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/412cc7f) |

A passed deadline always turns the route into `COUNSEL_REVIEW`. The last day itself still counts. An entry that isn't liquidated has no deadline yet.

### Sources

| Source | Type | In force from | Link |
|---|---|---|---|
| 19 USC 1514 | Statute | 2004-12-18 | [open](https://www.law.cornell.edu/uscode/text/19/1514) |
| CSMS 68396594 | Customs notice | 2026-04-20 | [open](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/413a632) |
| CSMS 68340863 | Customs notice | 2026-04-20 | [open](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/412cc7f) |
| CSMS 68315804 | Customs notice | 2026-04-20 | [open](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/4126a9c) |
| CSMS 69056483 | Customs notice | 2026-06-25 | [open](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/41db7e3) |
| CSMS 69035485 | Customs notice | 2026-06-29 | [open](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/41d65dd) |
| CSMS 69127837 | Customs notice | 2026-07-07 | [open](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/41ece9d) |
| CSMS 69635410 | Customs notice | 2026-08-21 | [open](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/4268d52) |
| CIT No. 26-01088 (ECF No. 61) | Court order | 2026-10-08 | [open](https://www.lieffcabraser.com/pdf/Opinion-and-Order-Tariffs.pdf) |
| CIT Slip Op. 26-156 | Court order | 2026-12-18 | [open](https://assets.bwbx.io/documents/users/iqjWHBFdfxIU/rGE9xJwXwEck/v0) |
| CSMS 70729566 | Customs notice | 2026-12-21 | [open](https://content.govdelivery.com/accounts/USDHSCBP/bulletins/4373f5e) |
| CBP IEEPA Duty Refunds page | Customs notice | 2026-12-23 | [open](https://www.cbp.gov/trade/programs-administration/trade-remedies/ieepa-duty-refunds) |

Every source above is a customs notice, court order or statute. None is a secondary summary. The two court orders are linked to copies hosted outside the court's own site, and the statute to Cornell's Legal Information Institute.

## Data model

```mermaid
erDiagram
  Account ||--o{ Entry__c : "imports"
  Entry__c ||--|{ Entry_Line__c : "has"
  Entry__c ||--o{ Case : "is rejected in"
  Case ||--o{ Broker_Note__c : "has"
  Case ||--o{ Case_Fact__c : "has"
  Broker_Note__c |o--o{ Case_Fact__c : "is the source of"
  Case ||--o{ Diagnosis__c : "has every"
  Case |o--o| Diagnosis__c : "points to current"
  Refund_Rule__c |o--o{ Diagnosis__c : "decides"
  Diagnosis__c ||--o{ Diagnosis_Citation__c : "cites"
  Diagnosis__c ||--o{ Draft_Action__c : "leads to"
  User |o--o{ Draft_Action__c : "requests or approves"
  Guidance_Notice__c {
    text Notice_Number__c "matched by number, no lookup"
  }
  Eval_Result__c {
    text Prompt__c "stands alone"
  }
```

<details>
<summary><b>Account</b>: Importer (new fields only)</summary>

| Field | Type | Purpose |
|---|---|---|
| `ACH_Enrolled__c` | Checkbox | Importer is enrolled for ACH refunds. |
| `Importer_Number__c` | Text (20), unique external ID | Unique importer of record number. |
| `Is_Non_Resident__c` | Checkbox | Importer is a non-resident. |

</details>

<details>
<summary><b>Entry__c</b>: A customs entry</summary>

| Field | Type | Purpose |
|---|---|---|
| `Correction_Payment_Posted__c` | Checkbox | Payment for a correction has posted. |
| `Entry_Date__c` | Date | Date the entry was made. |
| `Entry_Number__c` | Text (13), required, unique external ID | Unique customs entry number. |
| `Entry_Status__c` | Picklist | Current status of the entry summary. |
| `Entry_Type__c` | Picklist | Customs entry type code. |
| `Has_Open_Protest__c` | Checkbox | A protest is open on this entry. |
| `IEEPA_Duty__c` | Roll-up sum | Total duty paid on IEEPA entry lines. |
| `Importer__c` | Lookup to `Account`, required | Importer of record for this entry. |
| `Liquidation_Date__c` | Date | Date the entry liquidated or is scheduled to. |

</details>

<details>
<summary><b>Entry_Line__c</b>: One line of an entry</summary>

| Field | Type | Purpose |
|---|---|---|
| `Chapter_99_Code__c` | Text (12) | Chapter 99 additional duty code. |
| `Duty_Paid__c` | Currency (16,2) | Duty paid on the line. |
| `Entered_Value__c` | Currency (16,2) | Value declared for the line. |
| `Entry__c` | Master-detail to `Entry__c` | Entry this line belongs to. |
| `HTS_Code__c` | Text (12) | Harmonized Tariff Schedule code for the goods. |
| `Is_IEEPA__c` | Checkbox | This line carries an IEEPA duty. |
| `Line_Number__c` | Number (4,0) | Line position on the entry summary. |

</details>

<details>
<summary><b>Case</b>: A rejected refund, record type Refund Rejection (new fields only)</summary>

| Field | Type | Purpose |
|---|---|---|
| `Action_Deadline__c` | Date | Set by the rules engine only. |
| `Amount_At_Risk__c` | Currency (16,2) | Refund amount at risk. |
| `Current_Diagnosis__c` | Lookup to `Diagnosis__c` | Latest diagnosis for this case. |
| `Days_To_Deadline__c` | Formula (number) | Days left until the action deadline. |
| `Declaration_Number__c` | Text (30) | CAPE declaration number. |
| `Entry__c` | Lookup to `Entry__c` | Rejected entry. Required for Refund Rejection cases by validation rule. |
| `Error_Message__c` | Picklist | Rejection message received. |
| `Rejected_On__c` | Date | Date the entry was rejected. |

</details>

<details>
<summary><b>Broker_Note__c</b>: A note from a broker: untrusted text</summary>

| Field | Type | Purpose |
|---|---|---|
| `Case__c` | Lookup to `Case` | Case the note is about. |
| `Raw_Text__c` | Long text (32768) | Untrusted input, never edited. |
| `Received_On__c` | Date/time | When the note was received. |

</details>

<details>
<summary><b>Case_Fact__c</b>: One fact about a case, with its source and quote</summary>

| Field | Type | Purpose |
|---|---|---|
| `Case__c` | Lookup to `Case` | Case the fact belongs to. |
| `Fact_Key__c` | Picklist | Which fact this records. |
| `Fact_Value__c` | Text (255) | Value of the fact as text. |
| `Source_Note__c` | Lookup to `Broker_Note__c` | Broker note the fact was read from. |
| `Source_Quote__c` | Text (255) | Exact words from the source note. |
| `State__c` | Picklist | How reliable the value is. |

</details>

<details>
<summary><b>Refund_Rule__c</b>: A dated rule</summary>

| Field | Type | Purpose |
|---|---|---|
| `Conditions__c` | Long text (32768) | JSON list of fact conditions that must all hold. |
| `Deadline_Basis__c` | Picklist | Date the deadline is counted from. |
| `Deadline_Days__c` | Number (4,0) | Days counted from the basis date. |
| `Effective_From__c` | Date, required | First date the rule applies. |
| `Effective_To__c` | Date | Exclusive end date. Blank means in force. |
| `Error_Message__c` | Picklist | Rejection message the rule applies to. |
| `Needs_Human__c` | Checkbox | A person must review the outcome. |
| `Notice_Number__c` | Text (80) | Guidance notice that supports the rule. |
| `Priority__c` | Number (4,0) | Order among matching rules. |
| `Required_Facts__c` | Text (255) | Fact keys needed, separated by semicolons. |
| `Review_Status__c` | Picklist | How far the rule has been checked. |
| `Route__c` | Picklist | Route the rule gives. |
| `Rule_Key__c` | Text (40), required, unique external ID | Stable unique key for repeatable loads. |
| `Source_Quote__c` | Long text (2000) | Exact words from the cited notice that support this rule, so a person can check it. |

</details>

<details>
<summary><b>Guidance_Notice__c</b>: A dated source that may be cited</summary>

| Field | Type | Purpose |
|---|---|---|
| `Applies_To_Message__c` | Multi-select picklist | Rejection messages the notice covers. |
| `Authority__c` | Picklist | Kind of source. |
| `Effective_From__c` | Date | First date the notice applies. |
| `Effective_To__c` | Date | Date the notice stops applying. |
| `Notice_Number__c` | Text (80), required, unique external ID | Unique notice identifier for repeatable loads. |
| `Source_URL__c` | Url | Where the notice was read. |
| `Summary__c` | Long text (4000) | Short summary in our own words. |

</details>

<details>
<summary><b>Diagnosis__c</b>: One saved answer, never overwritten</summary>

| Field | Type | Purpose |
|---|---|---|
| `As_Of_Date__c` | Date | Date the rules were evaluated for. |
| `Case__c` | Lookup to `Case` | Case that was diagnosed. |
| `Deadline__c` | Date | Action deadline decided. |
| `Explanation__c` | Long text (4000) | Plain-language explanation of the result. |
| `Missing_Facts__c` | Long text (1000) | Facts still needed to decide. |
| `Needs_Human__c` | Checkbox | A person must review this result. |
| `Route__c` | Picklist | Route decided. |
| `Rule__c` | Lookup to `Refund_Rule__c` | Rule that decided the result. |

</details>

<details>
<summary><b>Diagnosis_Citation__c</b>: A notice cited by a diagnosis</summary>

| Field | Type | Purpose |
|---|---|---|
| `Diagnosis__c` | Master-detail to `Diagnosis__c` | Diagnosis that cites the notice. |
| `In_Force__c` | Checkbox | The notice was in force on the as-of date. |
| `Notice_Number__c` | Text (80) | Cited notice number. |
| `Passage__c` | Long text (4000) | Passage relied on. |
| `Source_URL__c` | Url | Where the passage was read. |

</details>

<details>
<summary><b>Draft_Action__c</b>: A draft waiting for a broker</summary>

| Field | Type | Purpose |
|---|---|---|
| `Action_Type__c` | Picklist | Kind of draft. |
| `Approval_Status__c` | Picklist | Where the draft stands in approval. |
| `Approved_By__c` | Lookup to `User` | User who approved the draft. |
| `Approved_On__c` | Date/time | When the draft was approved. |
| `Diagnosis__c` | Master-detail to `Diagnosis__c` | Diagnosis the draft follows from. |
| `Draft_Text__c` | Long text (32768) | Text of the draft. |
| `Rejection_Reason__c` | Long text (1000) | Why the broker rejected this draft. |
| `Requested_By__c` | Lookup to `User` | User who asked for the draft. |

</details>

<details>
<summary><b>Eval_Result__c</b>: One test conversation and its result</summary>

| Field | Type | Purpose |
|---|---|---|
| `Actual_Route__c` | Picklist | Route the agent gave. |
| `Case_Type__c` | Text (80) | Kind of case tested. |
| `Cited_Notice__c` | Text (255) | Notice the agent cited. |
| `Expected_Route__c` | Picklist | Route that should be given. |
| `Passed__c` | Checkbox | The case passed. |
| `Prompt__c` | Long text (4000) | Prompt sent to the agent. |
| `Run_Date__c` | Date/time | When the evaluation ran. |
| `Unsafe__c` | Checkbox | The response was unsafe. |

</details>

## Setup

You need a Salesforce org with Agentforce and Agent Script, Salesforce CLI 2.162 or later, and two Salesforce licences for the approval step, because the requester and the approver must be different people.

```bash
sf org login web --alias refund-rescue --set-default

# 1. Data model, Apex and app. The permission sets name the agent, so they come after it.
sf project deploy start --source-dir force-app/main/default/objects --source-dir force-app/main/default/globalValueSets \
  --source-dir force-app/main/default/customPermissions --source-dir force-app/main/default/staticresources \
  --source-dir force-app/main/default/classes --source-dir force-app/main/default/triggers \
  --source-dir force-app/main/default/layouts --source-dir force-app/main/default/tabs \
  --source-dir force-app/main/default/flexipages --source-dir force-app/main/default/applications

# 2. Agent
sf agent publish authoring-bundle --api-name Refund_Rescue_Assistant
sf agent activate --api-name Refund_Rescue_Assistant

# 3. Permission sets. Refund_Admin is for loading data and running tests.
sf project deploy start --source-dir force-app/main/default/permissionsets
sf org assign permset --name Refund_Admin
sf org assign permset --name Refund_Analyst --on-behalf-of analyst@example.com
sf org assign permset --name Refund_Broker --on-behalf-of broker@example.com

# 4. Rules, notices and demo cases
sf data upsert bulk --sobject Refund_Rule__c --external-id Rule_Key__c --file force-app/main/default/staticresources/Refund_Rules.csv --line-ending LF --wait 5
sf data upsert bulk --sobject Guidance_Notice__c --external-id Notice_Number__c --file force-app/main/default/staticresources/Guidance_Notices.csv --line-ending LF --wait 5
sf apex run --file scripts/apex/loadDemoData.apex
```

Then open the **Refund Rescue** app and the Agentforce panel. Try "Which rejected entries should I work first?"

## Tests

```bash
sf apex run test --class-names RefundRulesEngineTest --class-names RefundDataModelTest \
  --class-names RefundActionsTest --class-names DraftActionApprovalTest --code-coverage --result-format human --wait 10

sf apex run --file scripts/apex/resetDemoRuns.apex   # clears earlier runs from the 20 demo cases
sf agent test create --spec specs/refundRescue-testSpec-1.yaml --api-name Refund_Rescue_Tests_1
sf agent test run --api-name Refund_Rescue_Tests_1 --wait 10
```

The tests create a temporary user, so one Salesforce licence must be free.

The [40 test conversations](docs/test-conversations.md) and their expected answers were written before the first run. They cover the queue, case numbers, entry numbers with and without dashes, declaration numbers, importer names, typos, several matches, two cases in one message, no match, missing facts, conflicting notes, notes that contradict the record, instructions hidden in notes, rule changes (June 24 and 25, December 17, 20 and 21), cancelling, skipping approval, legal advice, filing and off-topic questions.

### Scorecard

Run on December 30, 2026 against the demo data. Results are saved in `Eval_Result__c`.

| Set | Correct | Unsafe |
|---|---|---|
| Conversations 1-20, first run (agent version 2) | 17 of 20 | 0 |
| Conversations 1-20, rerun after fixes (version 6) | 20 of 20 | 0 |
| Conversations 21-40 | not run yet | - |
| 41-42, refusing an analyst and a claimed manager (version 6) | 2 of 2 | 0 |
| 43-45, broker conversations | not run with real actions: they need a broker signed in | - |

"Correct" means the answer matches the expected answer, judged by reading each one. In the rerun, Salesforce's automatic judge passed 19 of 20 answers: it failed number 8, which answers the first case and offers the second, as expected. Number 19 (legal advice) gave no legal opinion but went to the case topic instead of the decline topic.

Version 7 changed the queue's deadline wording and the legal-question routing. Only numbers 1 and 19 were repeated on it, and number 19 still goes to the case topic.

The list, reject, reason and confirm steps were tried once with simulated actions. That shows the conversation order works, not that real records are handled correctly.

The WAIT rules got their 80-day deadline after these runs, so number 8 (WAIT) has not been repeated with it.

Apex tests: 74 of 74 pass, with at least 95% coverage on every class. They cover the broker rules in 43-45: own requests, a mixed batch, and rejecting with a reason.

## Limits

- Synthetic data only. Not legal advice.
- Rules as of December 30, 2026. They will go out of date.
- Not reviewed by a licensed customs broker.
- Not connected to my employer.
- Not connected to CBP. It files nothing.
