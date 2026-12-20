/* Day 117: Replication. Trace a leader write through a log, measure follower lag and demonstrate stale reads and catch-up.
   Java 17 standalone reference program. */
class Day117Replication{
 static class Replica{int seq,stock;Replica(int s,int v){seq=s;stock=v;}}
 public static void main(String[]args){int leader=8,logSeq=1;Replica f1=new Replica(1,8),f2=new Replica(0,10);
 System.out.println("Leader="+leader+" f1="+f1.stock+" stale f2="+f2.stock+" lag="+(logSeq-f2.seq));
 f2.stock=leader;f2.seq=logSeq;System.out.println("f2 after catch-up="+f2.stock);}}
