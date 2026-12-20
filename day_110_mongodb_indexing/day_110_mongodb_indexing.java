/* Day 110: MongoDB Indexing. Compare collection scans with secondary and compound indexes; interpret selectivity and index maintenance costs.
   Java 17 standalone reference program. */
import java.util.*;
class Day110MongoDBIndexing{
 record P(int id,String category,int price){}
 public static void main(String[]args){List<P>rows=new ArrayList<>();Map<String,List<Integer>>idx=new HashMap<>();String[]cats={"laptop","phone","chair"};
 for(int i=0;i<30000;i++){P p=new P(i,cats[i%3],10000+(i*137)%90000);rows.add(p);idx.computeIfAbsent(p.category(),k->new ArrayList<>()).add(i);}
 for(String c:cats){long a=System.nanoTime();long scan=rows.stream().filter(p->p.category().equals(c)).count();long b=System.nanoTime();System.out.println(c+" scan="+scan+" index="+idx.get(c).size()+" scan_us="+(b-a)/1000.0);}}}
