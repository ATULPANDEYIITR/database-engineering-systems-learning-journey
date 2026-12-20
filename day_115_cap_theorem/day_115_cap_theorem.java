/* Day 115: CAP Theorem. Calculate majority quorum and compare quorum-based consistency with local availability during a network partition.
   Java 17 standalone reference program. */
class Day115CAPTheorem{
 static void write(int acks,int value){int quorum=2;System.out.println("value="+value+" accepted="+(acks>=quorum)+" acknowledgements="+acks);}
 public static void main(String[]args){write(2,120);write(1,125);System.out.println("AP-style local writes may diverge; reconciliation is needed after healing.");}}
