/* Day 116: Distributed Databases. Model coordinator routing, single-shard reads, scatter-gather aggregates and explicit incomplete results.
   Java 17 standalone reference program. */
import java.util.*;
class Day116DistributedDatabases{
 record O(String id,String customer,int amount){}
 public static void main(String[]args){Map<String,List<O>>s=Map.of("north",List.of(new O("N1","C1",1200),new O("N2","C2",800)),"south",List.of(new O("S1","C3",1500)),"west",List.of(new O("W1","C1",700)));
 System.out.println("C1 point lookup routed to north");int total=0;for(String name:List.of("north","south")){int p=s.get(name).stream().mapToInt(O::amount).sum();total+=p;System.out.println(name+" partial="+p);}System.out.println("Partial total="+total+" complete=false (west unavailable)");}}
