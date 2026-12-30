/** Agent action for brokers. Lists drafts waiting for a decision that this broker may decide. */
public with sharing class PendingApprovalsFinder {
    private static final Integer MAX_LISTED = 10;

    public class Request {
        @InvocableVariable(label='how_many' description='How many drafts to list, 1 to 10. Blank means 10')
        public Integer how_many;
    }

    public class Result {
        @InvocableVariable(label='message' description='The waiting drafts in order, or why none can be shown')
        public String message;
    }

    @InvocableMethod(label='List_Pending_Approvals_For_Me' description='Lists drafts waiting for a broker, by amount at risk, then deadline')
    public static List<Result> pending(List<Request> requests) {
        List<Result> results = new List<Result>();
        for (Request r : requests) {
            Result res = new Result();
            res.message = DraftReview.isBroker() ? describe(r.how_many) : DraftReview.NOT_BROKER;
            results.add(res);
        }
        return results;
    }

    private static String describe(Integer howMany) {
        Integer wanted = howMany == null ? MAX_LISTED : Math.max(1, Math.min(MAX_LISTED, howMany));
        Id me = UserInfo.getUserId();
        // Someone else's requests only, because nobody may approve their own
        List<Draft_Action__c> waiting = [
            SELECT Id FROM Draft_Action__c
            WHERE Approval_Status__c = 'Requested' AND Requested_By__c != :me
            ORDER BY Diagnosis__r.Case__r.Amount_At_Risk__c DESC NULLS LAST, Diagnosis__r.Deadline__c ASC NULLS LAST, Name
            LIMIT :wanted
        ];
        Integer total = [SELECT COUNT() FROM Draft_Action__c WHERE Approval_Status__c = 'Requested' AND Requested_By__c != :me];
        Integer own = [SELECT COUNT() FROM Draft_Action__c WHERE Approval_Status__c = 'Requested' AND Requested_By__c = :me];

        Map<Id, DraftReview> reviews = DraftReview.load(new Map<Id, Draft_Action__c>(waiting).keySet());
        List<String> lines = new List<String>();
        List<String> together = new List<String>();
        for (Draft_Action__c row : waiting) {
            DraftReview review = reviews.get(row.Id);
            Diagnosis__c diagnosis = review.draft.Diagnosis__r;
            String blocked = review.approvalProblem();
            String batch = review.batchProblem();
            lines.add((lines.size() + 1) + '. ' + review.title()
                + '\n   Rejection: ' + diagnosis.Case__r.Error_Message__c
                + '\n   Deadline: ' + (diagnosis.Deadline__c == null ? 'none set' : String.valueOf(diagnosis.Deadline__c))
                + '\n   Cited notices: ' + (review.citations.isEmpty() ? 'none' : String.join(review.citations, ', '))
                + '\n   Key facts: ' + (review.keyFacts.isEmpty() ? 'none needed by the rule' : String.join(review.keyFacts, ', '))
                + '\n   Conflicts: ' + (review.conflicts.isEmpty() ? 'none among the recorded facts' : String.join(review.conflicts, ', '))
                + '\n   Broker notes on the case: ' + review.notes
                + '\n   Needs a person to decide: ' + (diagnosis.Needs_Human__c ? 'yes' : 'no')
                + '\n   Requested by: ' + review.draft.Requested_By__r?.Name
                + '\n   ' + (blocked != null ? 'Can\'t be approved: ' + blocked
                    : batch != null ? 'Approve on its own: ' + batch : 'Can be approved with others'));
            if (blocked == null && batch == null) {
                together.add(review.draft.Name);
            }
        }
        if (waiting.isEmpty()) {
            lines.add('No approval requests from other people are waiting.');
        } else {
            lines.add('Showing ' + waiting.size() + ' of ' + total + ' waiting, by amount at risk, then deadline.');
            lines.add('Can be approved together: ' + (together.isEmpty() ? 'none' : String.join(together, ', ')) + '.');
        }
        if (own > 0) {
            lines.add('You requested ' + own + ' yourself. Another broker must approve ' + (own == 1 ? 'it.' : 'those.'));
        }
        return String.join(lines, '\n');
    }
}