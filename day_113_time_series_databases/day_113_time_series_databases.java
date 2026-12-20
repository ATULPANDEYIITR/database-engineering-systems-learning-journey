/* Day 113: Time-Series Databases. Aggregate timestamped measurements into windows and apply retention based on event time.
   Java 17 standalone reference program. */
import java.util.*;
class Day113TimeSeriesDatabases{
 record R(String device,int minute,double value){}
 public static void main(String[]args){List<R>rows=List.of(new R("pump-1",0,41.2),new R("pump-1",0,42),new R("pump-1",1,43.1),new R("pump-2",0,38.4));Map<String,List<Double>>b=new TreeMap<>();
 for(R r:rows)b.computeIfAbsent(r.device()+"|"+r.minute(),k->new ArrayList<>()).add(r.value());
 b.forEach((k,v)->{double s=v.stream().mapToDouble(x->x).sum(),lo=v.stream().mapToDouble(x->x).min().orElseThrow(),hi=v.stream().mapToDouble(x->x).max().orElseThrow();System.out.println(k+" count="+v.size()+" avg="+s/v.size()+" min="+lo+" max="+hi);});}}
