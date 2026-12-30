/** Guidance notices that apply on a date. */
public with sharing class NoticesInForce {
    /** In the order asked for. The first day counts; the Effective To day does not, as with rules. */
    public static List<Guidance_Notice__c> onDate(List<String> numbers, Date asOf) {
        Map<String, Guidance_Notice__c> found = new Map<String, Guidance_Notice__c>();
        for (Guidance_Notice__c notice : [
            SELECT Notice_Number__c, Authority__c, Effective_From__c, Summary__c, Source_URL__c
            FROM Guidance_Notice__c
            WHERE Notice_Number__c IN :numbers
                AND Effective_From__c <= :asOf
                AND (Effective_To__c = NULL OR Effective_To__c > :asOf)
        ]) {
            found.put(notice.Notice_Number__c, notice);
        }
        List<Guidance_Notice__c> ordered = new List<Guidance_Notice__c>();
        for (String num : numbers) {
            if (found.containsKey(num)) {
                ordered.add(found.get(num));
            }
        }
        return ordered;
    }
}
