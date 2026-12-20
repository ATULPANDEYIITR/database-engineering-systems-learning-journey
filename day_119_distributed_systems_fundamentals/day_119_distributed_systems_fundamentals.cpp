/* Day 119: Distributed Systems Fundamentals. Use quorum, logical clocks and replicated-log acknowledgements to reason about coordination and partial failures.
   Compile with C++17 and warnings enabled. */
#include <algorithm>
#include <iostream>
#include <set>
using namespace std;
int main(){int a=1,b=1,aAfter=max(a,b)+1,quorum=2,votes=2;set<char>acks{'A','B'};
cout<<"Lamport A1="<<a<<" B1="<<b<<" A-after-receive="<<aAfter<<"\n";
cout<<"Leader elected="<<(votes>=quorum)<<" log committed="<<(acks.size()>=quorum)<<" quorum="<<quorum<<"\n";}
