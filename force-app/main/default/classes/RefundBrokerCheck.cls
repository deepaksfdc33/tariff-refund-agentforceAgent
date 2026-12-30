/** Tells the agent whether to show the broker topic. The broker actions check again themselves. */
public with sharing class RefundBrokerCheck {
    // Not used: Agentforce only publishes an action that has an input. The user is always the one signed in.
    public class Request {
        @InvocableVariable(label='topic' description='Why the check is made. Has no effect on the answer')
        public String topic;
    }

    public class Result {
        @InvocableVariable(label='is_broker' description='True when the signed-in user may review approvals')
        public Boolean is_broker;
    }

    @InvocableMethod(label='Is_The_User_A_Refund_Broker' description='Checks whether the signed-in user has broker rights')
    public static List<Result> check(List<Request> requests) {
        List<Result> results = new List<Result>();
        for (Request r : requests) {
            Result res = new Result();
            res.is_broker = DraftReview.isBroker();
            results.add(res);
        }
        return results;
    }
}