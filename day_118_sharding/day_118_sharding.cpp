/* Day 118: Sharding. Route tenants deterministically, compare key distribution and understand hot keys and rebalancing.
   Compile with C++17 and warnings enabled. */
#include <cstdint>
#include <iostream>
#include <string>
#include <vector>
using namespace std;
uint64_t hashKey(const string&s){uint64_t h=14695981039346656037ULL;for(unsigned char c:s){h^=c;h*=1099511628211ULL;}return h;}
int main(){vector<int>c(4);for(int i=0;i<1000;i++)c[hashKey("tenant-"+to_string(i))%4]++;
for(int i=0;i<4;i++)cout<<"shard-"<<i<<" tenants="<<c[i]<<"\n";cout<<"enterprise shard="<<hashKey("tenant-enterprise")%4<<"\n";}
