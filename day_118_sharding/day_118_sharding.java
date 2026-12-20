/* Day 118: Sharding. Route tenants deterministically, compare key distribution and understand hot keys and rebalancing.
   Java 17 standalone reference program. */
import java.nio.charset.StandardCharsets;import java.security.MessageDigest;
import java.util.Arrays;
class Day118Sharding{
 static long hash(String s){try{return java.nio.ByteBuffer.wrap(MessageDigest.getInstance("SHA-256").digest(s.getBytes(StandardCharsets.UTF_8))).getLong()&Long.MAX_VALUE;}catch(Exception e){throw new RuntimeException(e);}}
 public static void main(String[]args){int[]c=new int[4];for(int i=0;i<1000;i++)c[(int)(hash("tenant-"+i)%4)]++;System.out.println(Arrays.toString(c));System.out.println("enterprise shard="+hash("tenant-enterprise")%4);}}
