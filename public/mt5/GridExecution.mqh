#ifndef PLOTOS_GRID_EXECUTION
#define PLOTOS_GRID_EXECUTION
#include <Trade/Trade.mqh>
struct GridLock { long level; bool buy; bool uncertain; uint request_id; string key; };
class CTradeExecution {
private:
   string symbol,prefix;
   ulong magic;
   CTrade trade;
   GridLock locks[];
   ENUM_ORDER_TYPE_FILLING Filling() {
      long flags=SymbolInfoInteger(symbol,SYMBOL_FILLING_MODE);
      if((flags&SYMBOL_FILLING_FOK)!=0) return ORDER_FILLING_FOK;
      if((flags&SYMBOL_FILLING_IOC)!=0) return ORDER_FILLING_IOC;
      return ORDER_FILLING_RETURN;
   }
public:
   bool marginBlocked;
   void Init(string sym,ulong mg,string statePrefix) {
      symbol=sym;magic=mg;prefix=statePrefix; marginBlocked=false;
      trade.SetExpertMagicNumber(magic);trade.SetDeviationInPoints(20);trade.SetTypeFillingBySymbol(symbol);
      // Restore unresolved locks before allowing any orders after a restart.
      for(int i=GlobalVariablesTotal()-1;i>=0;i--) {
         string name=GlobalVariableName(i),marker=prefix+".lock.";
         if(StringFind(name,marker)!=0) continue;
         string rest=StringSubstr(name,StringLen(marker)),v[];
         if(StringSplit(rest,'|',v)!=2) continue;
         int n=ArraySize(locks);ArrayResize(locks,n+1);
         locks[n].level=StringToInteger(v[0]);locks[n].buy=v[1]=="B";
         locks[n].uncertain=true;locks[n].request_id=0;locks[n].key=name;
      }
   }
   double Normalize(double price) {
      double tick=SymbolInfoDouble(symbol,SYMBOL_TRADE_TICK_SIZE);
      return NormalizeDouble(MathRound(price/tick)*tick,(int)SymbolInfoInteger(symbol,SYMBOL_DIGITS));
   }
   bool PositionExists(string comment) {
      for(int i=PositionsTotal()-1;i>=0;i--) {
         ulong ticket=PositionGetTicket(i);
         if(ticket>0 && PositionGetString(POSITION_SYMBOL)==symbol && (ulong)PositionGetInteger(POSITION_MAGIC)==magic && PositionGetString(POSITION_COMMENT)==comment) return true;
      }
      return false;
   }
   bool OrderExists(string comment) {
      for(int i=OrdersTotal()-1;i>=0;i--) {
         ulong t=OrderGetTicket(i);
         if(t>0 && OrderGetString(ORDER_SYMBOL)==symbol && (ulong)OrderGetInteger(ORDER_MAGIC)==magic && OrderGetString(ORDER_COMMENT)==comment) return true;
      }
      return false;
   }
   int Count() {
      int n=0;for(int i=PositionsTotal()-1;i>=0;i--) {
         if(PositionGetTicket(i)>0 && PositionGetString(POSITION_SYMBOL)==symbol && (ulong)PositionGetInteger(POSITION_MAGIC)==magic) n++;
      } return n;
   }
   bool Locked(long k,bool buy) {
      for(int i=0;i<ArraySize(locks);i++) if(locks[i].level==k && locks[i].buy==buy) return true;
      return false;
   }
   int Lock(long k,bool buy) {
      int i=ArraySize(locks);ArrayResize(locks,i+1);
      locks[i].level=k;locks[i].buy=buy;locks[i].uncertain=false;locks[i].request_id=0;
      locks[i].key=prefix+".lock."+IntegerToString(k)+"|"+(buy?"B":"S");
      GlobalVariableSet(locks[i].key,(double)TimeCurrent());GlobalVariablesFlush();return i;
   }
   void Unlock(int i) {
      GlobalVariableDel(locks[i].key);
      for(int j=i;j<ArraySize(locks)-1;j++) locks[j]=locks[j+1];
      ArrayResize(locks,ArraySize(locks)-1);GlobalVariablesFlush();
   }
   void Reconcile(CGridStrategy &strategy) {
      HistorySelect(0,TimeCurrent());
      for(int i=ArraySize(locks)-1;i>=0;i--) {
         string comment=strategy.Comment(locks[i].level,locks[i].buy);
         if(PositionExists(comment)) { Unlock(i);continue; }
         if(OrderExists(comment)) continue;
         // An ambiguous timeout must NOT be blindly retried. Only a matching
         // terminal order result after this lock proves that the request is over.
         datetime since=(datetime)GlobalVariableGet(locks[i].key);
         bool confirmed=false;
         for(int j=HistoryOrdersTotal()-1;j>=0;j--) {
            ulong ticket=HistoryOrderGetTicket(j);
            if(HistoryOrderGetString(ticket,ORDER_SYMBOL)!=symbol || (ulong)HistoryOrderGetInteger(ticket,ORDER_MAGIC)!=magic || HistoryOrderGetString(ticket,ORDER_COMMENT)!=comment || (datetime)HistoryOrderGetInteger(ticket,ORDER_TIME_SETUP)<since) continue;
            ENUM_ORDER_STATE state=(ENUM_ORDER_STATE)HistoryOrderGetInteger(ticket,ORDER_STATE);
            if(state==ORDER_STATE_FILLED || state==ORDER_STATE_CANCELED || state==ORDER_STATE_REJECTED || state==ORDER_STATE_EXPIRED) { confirmed=true;break; }
         }
         if(confirmed) Unlock(i);
      }
   }
   void RequestResult(const MqlTradeRequest &request,const MqlTradeResult &result) {
      if(request.symbol!=symbol || request.magic!=magic) return;
      for(int i=ArraySize(locks)-1;i>=0;i--) {
         if(locks[i].request_id==0 || locks[i].request_id!=result.request_id) continue;
         if(result.retcode!=TRADE_RETCODE_TIMEOUT && result.retcode!=TRADE_RETCODE_CONNECTION && result.retcode!=TRADE_RETCODE_PLACED && result.retcode!=0) Unlock(i);
      }
   }
   bool Open(CGridStrategy &strategy,long level,bool buy,double lots,double target,ulong &ticket,double &fill,double &tp,uint &code) {
      string comment=strategy.Comment(level,buy); ticket=0;fill=0;tp=0;code=0;
      if(PositionExists(comment)||OrderExists(comment)||Locked(level,buy)||marginBlocked) return false;
      int lock=Lock(level,buy);
      for(int attempt=0;attempt<3;attempt++) {
         MqlTick tick;if(!SymbolInfoTick(symbol,tick)) { code=TRADE_RETCODE_PRICE_OFF;continue; }
         double price=buy?tick.ask:tick.bid;
         double required=0;
         if(!OrderCalcMargin(buy?ORDER_TYPE_BUY:ORDER_TYPE_SELL,symbol,lots,price,required) || required>AccountInfoDouble(ACCOUNT_MARGIN_FREE)) {
            marginBlocked=true;code=TRADE_RETCODE_NO_MONEY;Unlock(lock);return false;
         }
         // Do not assume free hedged margin: OrderCalcMargin plus OrderCheck
         // evaluates the actual account's existing exposure and broker rules.
         double stops=(double)MathMax(SymbolInfoInteger(symbol,SYMBOL_TRADE_STOPS_LEVEL),SymbolInfoInteger(symbol,SYMBOL_TRADE_FREEZE_LEVEL))*SymbolInfoDouble(symbol,SYMBOL_POINT);
         tp=Normalize(price+(buy?target:-target));
         if((buy?tp-tick.bid:tick.ask-tp)<stops) { code=TRADE_RETCODE_INVALID_STOPS;Unlock(lock);return false; }
         MqlTradeRequest request={};MqlTradeResult result={};MqlTradeCheckResult check={};
         request.action=TRADE_ACTION_DEAL;request.symbol=symbol;request.magic=magic;request.volume=lots;
         request.type=buy?ORDER_TYPE_BUY:ORDER_TYPE_SELL;request.price=price;request.sl=0;request.tp=tp;
         request.deviation=20;request.type_filling=Filling();request.comment=comment;
         if(!OrderCheck(request,check) || check.margin_free<0) { code=check.retcode;if(code==TRADE_RETCODE_NO_MONEY) marginBlocked=true;Unlock(lock);return false; }
         bool sent=OrderSend(request,result);code=result.retcode;locks[lock].request_id=result.request_id;
         if(sent && (code==TRADE_RETCODE_DONE || code==TRADE_RETCODE_DONE_PARTIAL)) {
            fill=result.price; ticket=result.order;
            // TP is already on the order. Re-align to actual fill if slippage
            // changed it, without dropping the existing server-side protection.
            for(int j=PositionsTotal()-1;j>=0;j--) {
               ulong position=PositionGetTicket(j);
               if(position>0 && PositionGetString(POSITION_SYMBOL)==symbol && (ulong)PositionGetInteger(POSITION_MAGIC)==magic && PositionGetString(POSITION_COMMENT)==comment) {
                  ticket=position;fill=PositionGetDouble(POSITION_PRICE_OPEN);
                  double exact=Normalize(fill+(buy?target:-target));
                  if(MathAbs(exact-PositionGetDouble(POSITION_TP))>SymbolInfoDouble(symbol,SYMBOL_TRADE_TICK_SIZE)/2) {
                     if(!trade.PositionModify(position,0,exact)) Print("TP_ADJUST_REJECTED ",position," ",trade.ResultRetcodeDescription());
                  }
                  tp=PositionGetDouble(POSITION_TP);break;
               }
            }
            // Keep the lock if position enumeration has not confirmed the fill.
            if(PositionExists(comment)) Unlock(lock);else locks[lock].uncertain=true;
            return true;
         }
         if(code==TRADE_RETCODE_TIMEOUT || code==TRADE_RETCODE_CONNECTION || code==TRADE_RETCODE_PLACED || (sent && code==0)) {
            locks[lock].uncertain=true;Print("UNRESOLVED_ORDER ",comment," code=",code,"; side locked pending confirmation");return false;
         }
         if(code!=TRADE_RETCODE_REQUOTE && code!=TRADE_RETCODE_PRICE_OFF && code!=TRADE_RETCODE_PRICE_CHANGED) break;
         // Confirmed no-fill response only: safe to retry with a fresh tick.
      }
      Unlock(lock);Print("ORDER_REJECTED ",comment," code=",code);return false;
   }
   bool CloseAll() {
      bool ok=true;
      for(int i=PositionsTotal()-1;i>=0;i--) {
         ulong ticket=PositionGetTicket(i);
         if(ticket==0 || PositionGetString(POSITION_SYMBOL)!=symbol || (ulong)PositionGetInteger(POSITION_MAGIC)!=magic) continue;
         bool closed=false;
         for(int retry=0;retry<3;retry++) {
            if(trade.PositionClose(ticket,20) && trade.ResultRetcode()==TRADE_RETCODE_DONE) { closed=true;break; }
            uint c=trade.ResultRetcode();if(c==TRADE_RETCODE_TIMEOUT || c==TRADE_RETCODE_CONNECTION) break;
         }
         if(!closed) { ok=false;Print("CLOSE_REJECTED ",ticket," ",trade.ResultRetcodeDescription()); }
      }
      return ok;
   }
};
#endif