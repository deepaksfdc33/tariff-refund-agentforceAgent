/**
 * Guards approval of draft actions. Who may approve, and that it isn't the requester, is left to the
 * validation rules, which run after this and see the stamped approver.
 */
public with sharing class DraftActionApproval {
    public static void beforeSave(List<Draft_Action__c> drafts, Map<Id, Draft_Action__c> oldDrafts) {
        List<Draft_Action__c> approving = new List<Draft_Action__c>();
        Set<Id> diagnosisIds = new Set<Id>();
        for (Draft_Action__c draft : drafts) {
            // An approved draft is final
            if (oldDrafts != null && oldDrafts.get(draft.Id).Approval_Status__c == 'Approved') {
                draft.addError('An approved draft can\'t be changed.');
            } else if (draft.Approval_Status__c == 'Approved') {
                approving.add(draft);
                diagnosisIds.add(draft.Diagnosis__c);
            } else if (String.isNotBlank(draft.Draft_Text__c) || draft.Approved_By__c != null || draft.Approved_On__c != null) {
                draft.addError('Draft text, Approved By and Approved On are set only by an approval.');
            }
        }
        if (approving.isEmpty()) {
            return;
        }

        Map<Id, Diagnosis__c> diagnoses = new Map<Id, Diagnosis__c>([
            SELECT Case__c, Route__c, Needs_Human__c, Deadline__c, Rule__r.Rule_Key__c, Case__r.CaseNumber,
                Case__r.Entry__r.Entry_Number__c, Case__r.Entry__r.Importer__r.Name,
                (SELECT Notice_Number__c, Source_URL__c FROM Citations__r ORDER BY Name)
            FROM Diagnosis__c
            WHERE Id IN :diagnosisIds
        ]);
        // Several at once only for confirmed, conflict-free RESUBMIT drafts, whichever way they are approved
        Map<Id, DraftReview> together = approving.size() > 1 && oldDrafts != null
            ? DraftReview.load(oldDrafts.keySet()) : new Map<Id, DraftReview>();
        for (Draft_Action__c draft : approving) {
            if (approving.size() > 1) {
                String problem = together.containsKey(draft.Id) ? together.get(draft.Id).batchProblem() : 'it can\'t be checked';
                if (problem != null) {
                    draft.addError('Approve this draft on its own, because ' + problem + '.');
                    continue;
                }
            }
            Diagnosis__c diagnosis = diagnoses.get(draft.Diagnosis__c);
            // Never approve what can't be checked
            if (diagnosis == null) {
                draft.addError('The diagnosis couldn\'t be read, so this draft can\'t be approved.');
            } else if (diagnosis.Needs_Human__c) {
                draft.addError('The diagnosis says a person must decide, so this draft can\'t be approved.');
            } else if (diagnosis.Deadline__c < Date.today()) {
                draft.addError('The deadline ' + String.valueOf(diagnosis.Deadline__c) + ' has passed, so this draft can\'t be approved.');
            } else if (answerChanged(diagnosis)) {
                draft.addError('The rules give a different answer today than when approval was requested. Diagnose the case again.');
            } else {
                // Whatever the caller supplied is overwritten
                draft.Approved_By__c = UserInfo.getUserId();
                draft.Approved_On__c = System.now();
                draft.Draft_Text__c = text(draft, diagnosis);
            }
        }
    }

    /** The request may be days old: rules, facts and deadlines can change before a broker looks at it. */
    private static Boolean answerChanged(Diagnosis__c diagnosis) {
        RefundRulesEngine.Result today = RefundRulesEngine.evaluate(diagnosis.Case__c, Date.today());
        return today.needsHuman || today.route != diagnosis.Route__c;
    }

    private static String text(Draft_Action__c draft, Diagnosis__c diagnosis) {
        List<String> lines = new List<String>{
            'Draft: ' + (draft.Action_Type__c == null ? 'action not recorded' : draft.Action_Type__c),
            'Case: ' + diagnosis.Case__r?.CaseNumber,
            'Entry: ' + diagnosis.Case__r?.Entry__r?.Entry_Number__c,
            'Importer: ' + diagnosis.Case__r?.Entry__r?.Importer__r?.Name,
            'Route: ' + diagnosis.Route__c,
            'Rule: ' + (diagnosis.Rule__r == null ? 'not recorded' : diagnosis.Rule__r.Rule_Key__c),
            'Deadline: ' + (diagnosis.Deadline__c == null ? 'none set' : String.valueOf(diagnosis.Deadline__c))
        };
        for (Diagnosis_Citation__c citation : diagnosis.Citations__r) {
            lines.add('Cited: ' + citation.Notice_Number__c + ' ' + citation.Source_URL__c);
        }
        if (diagnosis.Citations__r.isEmpty()) {
            lines.add('No notice is cited.');
        }
        lines.add('Draft only. Nothing has been filed.');
        return String.join(lines, '\n');
    }
}
