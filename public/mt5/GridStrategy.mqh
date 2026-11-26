#ifndef PLOTOS_GRID_STRATEGY
#define PLOTOS_GRID_STRATEGY
// Pure strategy math. No quotes, orders, account access or broker dependencies.
class CGridStrategy {
public:
   double anchor, step;
   long current;
   bool backfill;
   void Configure(double a,double s,long k,bool fill) { anchor=a;step=s;current=k;backfill=fill; }
   double Level(long k) { return anchor+k*step; }
   long Reached(double bid) {
      if(bid>=Level(current+1)) return (long)MathFloor((bid-anchor)/step);
      if(bid<=Level(current-1)) return (long)MathCeil((bid-anchor)/step);
      return current;
   }
   int Changes(double bid,long &levels[]) {
      ArrayResize(levels,0);
      long next=Reached(bid);
      if(next==current) return 0;
      long direction=(next>current?1:-1);
      if(!backfill) { ArrayResize(levels,1);levels[0]=next; }
      else {
         long count=(long)MathAbs((double)(next-current));
         // Large gaps are processed explicitly, never silently backfilled beyond capacity.
         if(count>100000) return -1;
         ArrayResize(levels,(int)count);
         for(int i=0;i<(int)count;i++) levels[i]=current+direction*(i+1);
      }
      current=next;
      return ArraySize(levels);
   }
   string Comment(long k,bool buy) { return "G|"+IntegerToString(k)+"|"+(buy?"B":"S"); }
   bool Parse(string comment,long &k,bool &buy) {
      string parts[];
      if(StringSplit(comment,'|',parts)!=3 || parts[0]!="G" || (parts[2]!="B" && parts[2]!="S")) return false;
      k=StringToInteger(parts[1]);buy=parts[2]=="B";
      // Reject malformed IDs (StringToInteger alone would accept garbage).
      return parts[1]==IntegerToString(k);
   }
};
#endif