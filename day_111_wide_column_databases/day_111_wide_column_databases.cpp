/* Day 111: Wide-Column Databases. Design partition keys and clustering columns for bounded, predictable access to device histories.
   Compile with C++17 and warnings enabled. */
#include <algorithm>
#include <iostream>
#include <map>
#include <string>
#include <vector>
using namespace std;
struct R{string time;double value;};
int main(){map<string,vector<R>>p{{"sensor-1",{{"10:00",21.4},{"10:05",21.8},{"10:10",22.1}}},{"sensor-2",{{"10:00",19.2}}}};
for(auto&[k,v]:p)sort(v.begin(),v.end(),[](auto&a,auto&b){return a.time<b.time;});
for(auto&r:p["sensor-1"])if(r.time>="10:03"&&r.time<="10:10")cout<<r.time<<" "<<r.value<<"\n";
for(auto&[k,v]:p)cout<<k<<" partition_size="<<v.size()<<"\n";}
