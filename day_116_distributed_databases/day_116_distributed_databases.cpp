/* Day 116: Distributed Databases. Model coordinator routing, single-shard reads, scatter-gather aggregates and explicit incomplete results.
   Compile with C++17 and warnings enabled. */
#include <iostream>
#include <map>
#include <string>
#include <vector>
using namespace std;
struct O{string id,customer;int amount;};
int main(){map<string,vector<O>>s{{"north",{{"N1","C1",1200},{"N2","C2",800}}},{"south",{{"S1","C3",1500}}},{"west",{{"W1","C1",700}}}};
cout<<"C1 point lookup routed to north\n";int total=0;for(auto&[name,rows]:s){if(name=="west")continue;int p=0;for(auto&o:rows)p+=o.amount;total+=p;cout<<name<<" partial="<<p<<"\n";}cout<<"Partial total="<<total<<" complete=false\n";}
