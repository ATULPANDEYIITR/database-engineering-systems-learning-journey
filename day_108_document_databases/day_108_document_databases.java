/* Day 108: Document Databases. Model flexible JSON-like documents, validate shared fields, query nested attributes and perform safe partial updates.
   Java 17 standalone reference program. */
import java.util.*;
class Day108DocumentDatabases{
 public static void main(String[]args){Map<String,Map<String,String>>docs=new LinkedHashMap<>();
 docs.put("P1",new HashMap<>(Map.of("name","Laptop","ram_gb","16","storage_gb","512")));
 docs.put("P2",new HashMap<>(Map.of("name","Phone","camera_mp","50","battery_mah","5000")));
 docs.forEach((id,d)->{if(d.get("name")==null)throw new IllegalArgumentException("missing name");});
 docs.forEach((id,d)->{if("16".equals(d.get("ram_gb")))System.out.println("Nested match "+id);});
 docs.get("P1").put("ram_gb","32");System.out.println("Partial update keeps storage="+docs.get("P1").get("storage_gb"));}}
