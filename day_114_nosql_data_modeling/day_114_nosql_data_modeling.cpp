/* Day 114: NoSQL Data Modeling. Choose embedded and referenced data from access patterns, growth limits and historical consistency requirements.
   Compile with C++17 and warnings enabled. */
#include <iostream>
#include <string>
#include <vector>
using namespace std;
struct Line{string sku,name;int purchasePrice,qty;};
int main(){vector<Line>order{{"SKU-1","Keyboard",2300,2}};int total=0;for(auto&x:order)total+=x.purchasePrice*x.qty;
int currentPrice=2700;cout<<"Historical total="<<total<<" current catalogue price="<<currentPrice<<" stored purchase price="<<order[0].purchasePrice<<"\n";}
