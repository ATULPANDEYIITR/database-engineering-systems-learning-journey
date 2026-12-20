/* Day 113: Time-Series Databases. Aggregate timestamped measurements into windows and apply retention based on event time.
   Compile with C++17 and warnings enabled. */
#include <algorithm>
#include <iostream>
#include <map>
#include <string>
#include <vector>
using namespace std;
int main(){map<pair<string,int>,vector<double>>b{{{"pump-1",0},{41.2,42.0}},{{"pump-1",1},{43.1}},{{"pump-2",0},{38.4}}};
for(auto&[k,v]:b){double s=0,lo=v[0],hi=v[0];for(double x:v){s+=x;lo=min(lo,x);hi=max(hi,x);}cout<<k.first<<" minute+"<<k.second<<" count="<<v.size()<<" avg="<<s/v.size()<<" min="<<lo<<" max="<<hi<<"\n";}}
