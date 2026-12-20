/* Day 109: MongoDB Fundamentals. Implement collection CRUD, unique document identifiers, compound query predicates and field projections.
   Java 17 standalone reference program. */
import java.util.*;
class Day109MongoDBFundamentals{
 record Ticket(String customer,String status,int priority){}
 public static void main(String[]args){Map<String,Ticket>c=new LinkedHashMap<>();
 c.put("T1",new Ticket("Asha","open",5));c.put("T2",new Ticket("Ravi","open",2));c.put("T3",new Ticket("Mina","resolved",4));
 c.forEach((id,t)->{if(t.status().equals("open")&&t.priority()>=4)System.out.println("Find "+id+" "+t.customer());});
 Ticket t=c.get("T1");c.put("T1",new Ticket(t.customer(),"in_progress",t.priority()));c.remove("T3");System.out.println("Remaining="+c.keySet());}}
