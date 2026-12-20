/* Day 111: Wide-Column Databases. Design partition keys and clustering columns for bounded, predictable access to device histories.
   Java 17 standalone reference program. */
import java.util.*;
class Day111WideColumnDatabases{
 record R(String time,double value){}
 public static void main(String[]args){Map<String,List<R>>p=new HashMap<>();
 p.put("sensor-1",new ArrayList<>(List.of(new R("10:00",21.4),new R("10:05",21.8),new R("10:10",22.1))));
 p.put("sensor-2",new ArrayList<>(List.of(new R("10:00",19.2))));p.values().forEach(v->v.sort(Comparator.comparing(R::time)));
 p.get("sensor-1").stream().filter(r->r.time().compareTo("10:03")>=0&&r.time().compareTo("10:10")<=0).forEach(System.out::println);
 p.forEach((k,v)->System.out.println(k+" partition_size="+v.size()));}}
