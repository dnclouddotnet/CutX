#include <stdbool.h>
#include <stdio.h>
#include <assert.h>
#define CUTX_STUB
#define CUTX_LOGIC_ONLY
#include "../CutX.m"
int main(){CutState s={0};
 CutBegin(&s,10,0);assert(!CutObserve(&s,10,1,.05));assert(!CutObserve(&s,11,0,.1));assert(CutObserve(&s,11,1,.15));assert(CutConsume(&s,11,1,9));assert(!CutConsume(&s,11,1,10));
 CutBegin(&s,10,0);CutObserve(&s,11,1,.1);assert(!CutConsume(&s,12,1,5)); // copied elsewhere
 CutBegin(&s,10,0);CutObserve(&s,10,1,2.1);assert(!s.armed);assert(!CutConsume(&s,11,1,3)); // no selection
 CutBegin(&s,10,0);CutObserve(&s,11,1,.1);CutObserve(&s,12,1,.2);assert(CutConsume(&s,12,1,5));
 CutBegin(&s,10,0);assert(!CutConsume(&s,11,1,30));
 CutBegin(&s,10,0);CutObserve(&s,11,1,.1);CutCancel(&s);assert(!CutConsume(&s,11,1,1));puts("logic ok");}
