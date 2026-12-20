/* Day 110: MongoDB Indexing. Compare collection scans with secondary and compound indexes; interpret selectivity and index maintenance costs.
   Compile with C++17 and warnings enabled. */
#include <chrono>
#include <iostream>
#include <map>
#include <string>
#include <vector>
using namespace std;
struct P{int id,price;string category;};
int main(){vector<P>rows;map<string,vector<int>>idx;string cats[]={"laptop","phone","chair"};
for(int i=0;i<30000;i++){P p{i,10000+(i*137)%90000,cats[i%3]};rows.push_back(p);idx[p.category].push_back(i);}
for(string c:cats){auto a=chrono::steady_clock::now();int scan=0;for(auto&p:rows)if(p.category==c)scan++;auto b=chrono::steady_clock::now();cout<<c<<" scan="<<scan<<" index="<<idx[c].size()<<" scan_us="<<chrono::duration_cast<chrono::microseconds>(b-a).count()<<"\n";}}
