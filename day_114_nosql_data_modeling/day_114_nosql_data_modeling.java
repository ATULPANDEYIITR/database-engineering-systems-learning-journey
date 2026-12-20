/* Day 114: NoSQL Data Modeling. Choose embedded and referenced data from access patterns, growth limits and historical consistency requirements.
   Java 17 standalone reference program. */
import java.util.*;
class Day114NoSQLDataModeling{
 record Line(String sku,String snapshotName,int purchasePrice,int qty){}
 public static void main(String[]args){List<Line>order=List.of(new Line("SKU-1","Keyboard",2300,2));int total=order.stream().mapToInt(x->x.purchasePrice()*x.qty()).sum();
 System.out.println("Historical total="+total+" current catalogue price=2700 stored purchase price="+order.get(0).purchasePrice());}}
