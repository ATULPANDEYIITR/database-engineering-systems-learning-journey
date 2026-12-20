/* Day 115: CAP Theorem. Calculate majority quorum and compare quorum-based consistency with local availability during a network partition.
   Compile with C++17 and warnings enabled. */
#include <iostream>
using namespace std;
int main(){int quorum=3/2+1;auto write=[&](int acks,int value){cout<<"value="<<value<<" accepted="<<(acks>=quorum)<<" acks="<<acks<<" quorum="<<quorum<<"\n";};
write(2,120);write(1,125);cout<<"Local acceptance may create divergent values; reconcile after healing.\n";}
