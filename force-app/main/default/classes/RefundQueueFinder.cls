/** Agent action. Lists the open refund rejection cases in the order to work them. */
public with sharing class RefundQueueFinder {
    public class Request {
        @InvocableVariable(label='how_many' description='How many cases to list, 1 to 10. Blank means 5')
        public Integer how_many;
    }

    public class Result {
        @InvocableVariable(label='message' description='The ranked list of cases')
        public String message;
    }

    @InvocableMethod(label='Which_Rejected_Entries_To_Work_First' description='Ranks open refund rejections by amount at risk, then by deadline')
    public static List<Result> rank(List<Request> requests) {
        List<Case> top = [
            SELECT CaseNumber, Error_Message__c, Amount_At_Risk__c, Action_Deadline__c, Current_Diagnosis__c, Entry__r.Entry_Number__c,
                Entry__r.Importer__r.Name
            FROM Case
            WHERE RecordType.DeveloperName = 'Refund_Rejection' AND IsClosed = FALSE
            ORDER BY Amount_At_Risk__c DESC NULLS LAST, Action_Deadline__c ASC NULLS LAST, CaseNumber
            LIMIT 10
        ];
        Integer total = [SELECT COUNT() FROM Case WHERE RecordType.DeveloperName = 'Refund_Rejection' AND IsClosed = FALSE];

        List<Result> results = new List<Result>();
        for (Request r : requests) {
            Integer wanted = r.how_many == null ? 5 : Math.max(1, Math.min(10, r.how_many));
            List<String> lines = new List<String>();
            if (r.how_many != null && r.how_many != wanted) {
                lines.add('I can list 1 to 10 cases, so this shows up to ' + wanted + '.');
            }
            for (Integer i = 0; i < Math.min(wanted, top.size()); i++) {
                Case c = top[i];
                lines.add((i + 1) + '. Case ' + c.CaseNumber + ' | ' + RefundCaseFinder.importerName(c) + ' | '
                    + c.Entry__r?.Entry_Number__c + ' | ' + c.Error_Message__c + ' | ' + RefundCaseFinder.money(c.Amount_At_Risk__c)
                    + ' | ' + deadline(c));
            }
            lines.add('Open refund rejection cases in all: ' + total + '.');
            Result res = new Result();
            res.message = String.join(lines, '\n');
            results.add(res);
        }
        return results;
    }

    private static String deadline(Case c) {
        Date due = c.Action_Deadline__c;
        if (due == null) {
            // "Not checked" is not "none": an undiagnosed case may have a deadline running
            return c.Current_Diagnosis__c == null ? 'deadline not checked yet' : 'last check gave no deadline';
        }
        Integer days = Date.today().daysBetween(due);
        return days < 0 ? 'deadline passed on ' + String.valueOf(due) : days + ' days to deadline';
    }
}