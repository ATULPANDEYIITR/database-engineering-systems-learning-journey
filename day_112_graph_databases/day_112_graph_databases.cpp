/* Day 112: Graph Databases. Represent relationships as nodes and edges, then traverse an unweighted graph using breadth-first search.
   Compile with C++17 and warnings enabled. */
#include <iostream>
#include <map>
#include <queue>
#include <set>
#include <string>
#include <vector>
using namespace std;
int main(){map<string,vector<string>>g;auto e=[&](string a,string b){g[a].push_back(b);g[b].push_back(a);};e("C1","D1");e("C2","D1");e("C2","A1");e("C3","A1");
queue<vector<string>>q;q.push({"C1"});set<string>seen{"C1"};while(!q.empty()){auto p=q.front();q.pop();auto n=p.back();if(n=="C3"){for(auto&x:p)cout<<x<<" ";cout<<"\n";return 0;}for(auto&x:g[n])if(seen.insert(x).second){auto z=p;z.push_back(x);q.push(z);}}cout<<"unreachable\n";}
