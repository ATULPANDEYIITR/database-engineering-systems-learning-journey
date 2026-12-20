/* Day 109: MongoDB Fundamentals. Implement collection CRUD, unique document identifiers, compound query predicates and field projections.
   Compile with C++17 and warnings enabled. */
#include <iostream>
#include <map>
#include <string>
using namespace std;
struct Ticket{string customer,status;int priority;};
int main(){map<string,Ticket>c{{"T1",{"Asha","open",5}},{"T2",{"Ravi","open",2}},{"T3",{"Mina","resolved",4}}};
for(auto&[id,t]:c)if(t.status=="open"&&t.priority>=4)cout<<"Find "<<id<<" "<<t.customer<<"\n";
c["T1"].status="in_progress";cout<<"Updated T1; deleted T3="<<c.erase("T3")<<" remaining="<<c.size()<<"\n";}
