/* Day 108: Document Databases. Model flexible JSON-like documents, validate shared fields, query nested attributes and perform safe partial updates.
   Compile with C++17 and warnings enabled. */
#include <iostream>
#include <map>
#include <string>
using namespace std;
struct Doc{string name;map<string,string> attributes;int version;};
int main(){map<string,Doc>d{{"P1",{"Laptop",{{"ram_gb","16"},{"storage_gb","512"}},1}},
{"P2",{"Phone",{{"camera_mp","50"},{"battery_mah","5000"}},1}}};
for(auto&[id,x]:d)if(x.attributes.count("ram_gb")&&x.attributes["ram_gb"]=="16")cout<<"Nested match "<<id<<"\n";
d["P1"].attributes["ram_gb"]="32";d["P1"].version++;
cout<<"Partial update keeps storage="<<d["P1"].attributes["storage_gb"]<<"\n";}
