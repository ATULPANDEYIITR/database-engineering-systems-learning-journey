/* Day 112: Graph Databases. Represent relationships as nodes and edges, then traverse an unweighted graph using breadth-first search.
   Java 17 standalone reference program. */
import java.util.*;
class Day112GraphDatabases{
 public static void main(String[]args){Map<String,List<String>>g=new HashMap<>();String[][]edges={{"C1","D1"},{"C2","D1"},{"C2","A1"},{"C3","A1"}};
 for(String[]e:edges){g.computeIfAbsent(e[0],k->new ArrayList<>()).add(e[1]);g.computeIfAbsent(e[1],k->new ArrayList<>()).add(e[0]);}
 Queue<List<String>>q=new ArrayDeque<>();Set<String>seen=new HashSet<>();q.add(List.of("C1"));seen.add("C1");
 while(!q.isEmpty()){List<String>p=q.remove();String n=p.get(p.size()-1);if(n.equals("C3")){System.out.println("Shortest path "+p);break;}
 for(String x:g.getOrDefault(n,List.of()))if(seen.add(x)){List<String>z=new ArrayList<>(p);z.add(x);q.add(z);}}}}
