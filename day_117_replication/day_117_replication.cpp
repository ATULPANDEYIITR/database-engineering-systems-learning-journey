/* Day 117: Replication. Trace a leader write through a log, measure follower lag and demonstrate stale reads and catch-up.
   Compile with C++17 and warnings enabled. */
#include <iostream>
using namespace std;
int main(){int leader=8,f1=8,f2=10,logSequence=1,f1Applied=1,f2Applied=0;
cout<<"leader="<<leader<<" f1="<<f1<<" stale_f2="<<f2<<" f2_lag="<<logSequence-f2Applied<<"\n";
f2=leader;f2Applied=logSequence;cout<<"f2 after catch-up="<<f2<<" lag="<<logSequence-f2Applied<<"\n";}
