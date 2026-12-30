/** Contract only. The logic is written by the project owner. */
public with sharing class RefundRulesEngine {
    public class Result {
        @AuraEnabled public String route;
        @AuraEnabled public Date deadline;
        @AuraEnabled public List<String> missingFacts;
        @AuraEnabled public Boolean needsHuman;
        @AuraEnabled public String ruleKey;
        @AuraEnabled public List<String> noticeNumbers;
        @AuraEnabled public String message;
    }

    public class NotImplementedException extends Exception {}

    public static Result evaluate(Id caseId, Date asOfDate) {
        throw new NotImplementedException('RefundRulesEngine.evaluate is not written yet.');
    }
}
