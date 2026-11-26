#property strict
#property version "1.00"
#property description "US30 fixed-lot hedged grid. No stop loss. Hedging account only."
#include "GridStrategy.mqh"
#include "GridExecution.mqh"

input double StepPts=20.0; // Index price units, NOT _Point multiples
input double TpPts=20.0;
input double Lot=1.0;
input ulong Magic=30020;
input string StartTime=""; // Optional server HH:MM; blank = 09:30 New York
input string EndTime="";   // Optional server HH:MM; blank = 10:00 New York
input bool BackfillSkipped=false;
input int MaxOpenPositions=0;
input double MinMarginLevelPct=0;
input double EquityTarget=0; // Absolute account equity threshold; 0 disabled
input double MaxDrawdownMoney=0; // From cycle-start account equity; 0 disabled
input int ServerUtcOffsetMinutes=100000; // Auto live; set broker offset for tester
input bool ResetCycle=false; // Reset only with no matching open positions/orders

CGridStrategy strategy;
CTradeExecution execution;
string state;
bool anchored=false,halted=false,closing=false;
double initialEquity=0;
int logFile=INVALID_HANDLE;
struct GridTask { long level;bool buy; };
GridTask tasks[];

datetime UtcDate(int y,int m,int day,int hour) {
   MqlDateTime d={};d.year=y;d.mon=m;d.day=day;d.hour=hour;return StructToTime(d);
}
int Sunday(int y,int month,int ordinal) {
   MqlDateTime d;TimeToStruct(UtcDate(y,month,1,0),d);
   return 1+(7-d.day_of_week)%7+(ordinal-1)*7;
}
bool NyDst(datetime utc) {
   MqlDateTime d;TimeToStruct(utc,d);
   // US DST since 2007: second Sunday March 07:00 UTC to first Sunday Nov 06:00 UTC.
   return utc>=UtcDate(d.year,3,Sunday(d.year,3,2),7) && utc<UtcDate(d.year,11,Sunday(d.year,11,1),6);
}
int Minutes(string value) {
   string v[];if(StringSplit(value,':',v)!=2) return -1;
   int h=(int)StringToInteger(v[0]),m=(int)StringToInteger(v[1]);
   if(StringLen(v[0])!=2 || StringLen(v[1])!=2 || h<0 || h>23 || m<0 || m>59 || StringFormat("%02d:%02d",h,m)!=value) return -1;
   return h*60+m;
}
bool InsideWindow() {
   datetime server=TimeTradeServer();if(server==0) server=TimeCurrent();
   MqlDateTime d;
   if(StartTime!="") {
      TimeToStruct(server,d);int now=d.hour*60+d.min,start=Minutes(StartTime),end=Minutes(EndTime);
      if(d.day_of_week==0 || d.day_of_week==6) return false;
      return end>start ? now>=start && now<end : now>=start || now<end;
   }
   int offset=ServerUtcOffsetMinutes;
   if(offset==100000) offset=(int)MathRound((double)(server-TimeGMT())/60.0);
   datetime utc=server-offset*60;
   datetime ny=utc+(NyDst(utc)?-4:-5)*3600;
   TimeToStruct(ny,d);
   if(d.day_of_week==0 || d.day_of_week==6) return false;
   int minute=d.hour*60+d.min;
   return minute>=570 && minute<600;
}
double Floating() {
   double total=0;
   for(int i=PositionsTotal()-1;i>=0;i--) {
      if(PositionGetTicket(i)>0 && PositionGetString(POSITION_SYMBOL)==_Symbol && (ulong)PositionGetInteger(POSITION_MAGIC)==Magic) total+=PositionGetDouble(POSITION_PROFIT)+PositionGetDouble(POSITION_SWAP);
   } return total;
}
void Log(string event,ulong ticket=0,long level=0,string side="",double price=0,double tp=0) {
   MqlTick tick={};SymbolInfoTick(_Symbol,tick);
   double margin=AccountInfoDouble(ACCOUNT_MARGIN),ml=margin>0?AccountInfoDouble(ACCOUNT_EQUITY)/margin*100:0;
   if(logFile!=INVALID_HANDLE) {
      FileWrite(logFile,TimeToString(TimeCurrent(),TIME_DATE|TIME_SECONDS),event,ticket,level,side,price,tp,tick.ask-tick.bid,Floating(),AccountInfoDouble(ACCOUNT_BALANCE),AccountInfoDouble(ACCOUNT_EQUITY),ml,execution.Count());
      FileFlush(logFile);
   }
}
void Persist() {
   GlobalVariableSet(state+".anchor",strategy.anchor);
   GlobalVariableSet(state+".level",(double)strategy.current);
   GlobalVariableSet(state+".equity",initialEquity);
   GlobalVariableSet(state+".halted",halted?1:0);
   GlobalVariableSet(state+".closing",closing?1:0);GlobalVariablesFlush();
}
void RemoveTask(long level,bool buy) {
   for(int i=ArraySize(tasks)-1;i>=0;i--) {
      if(tasks[i].level!=level || tasks[i].buy!=buy) continue;
      for(int j=i;j<ArraySize(tasks)-1;j++) tasks[j]=tasks[j+1];
      ArrayResize(tasks,ArraySize(tasks)-1);
   }
}
void Queue(long level) {
   for(int direction=0;direction<2;direction++) {
      bool buy=direction==0;string comment=strategy.Comment(level,buy);
      if(execution.PositionExists(comment)||execution.OrderExists(comment)) continue;
      bool queued=false;for(int j=0;j<ArraySize(tasks);j++) if(tasks[j].level==level && tasks[j].buy==buy) queued=true;
      if(queued) continue;
      int n=ArraySize(tasks);ArrayResize(tasks,n+1);tasks[n].level=level;tasks[n].buy=buy;
   }
}
void ProcessTasks() {
   for(int i=ArraySize(tasks)-1;i>=0;i--) {
      long level=tasks[i].level;bool buy=tasks[i].buy;
      // A skipped/rejected entry is never opened later away from its active level.
      if(level!=strategy.current && !BackfillSkipped) { RemoveTask(level,buy);continue; }
      if(execution.PositionExists(strategy.Comment(level,buy))) { RemoveTask(level,buy);continue; }
      if(MaxOpenPositions>0 && execution.Count()>=MaxOpenPositions) continue;
      double margin=AccountInfoDouble(ACCOUNT_MARGIN);
      if(MinMarginLevelPct>0 && margin>0 && AccountInfoDouble(ACCOUNT_EQUITY)/margin*100<MinMarginLevelPct) continue;
      ulong ticket;double fill,tp;uint code;
      if(execution.Open(strategy,level,buy,Lot,TpPts,ticket,fill,tp,code)) {
         Log("OPEN",ticket,level,buy?"BUY":"SELL",fill,tp);RemoveTask(level,buy);
      } else if(code!=0) {
         Log("REJECT_"+IntegerToString(code),0,level,buy?"BUY":"SELL");
         // Three confirmed retries exhausted: continue at future levels instead of spamming.
         if(code!=TRADE_RETCODE_TIMEOUT && code!=TRADE_RETCODE_CONNECTION && code!=TRADE_RETCODE_PLACED) RemoveTask(level,buy);
      }
   }
}
int OnInit() {
   if(AccountInfoInteger(ACCOUNT_MARGIN_MODE)!=ACCOUNT_MARGIN_MODE_RETAIL_HEDGING) { Print("Hedging account required");return INIT_FAILED; }
   if(StepPts<=0 || TpPts<=0 || Lot<=0 || MaxOpenPositions<0 || MinMarginLevelPct<0 || EquityTarget<0 || MaxDrawdownMoney<0) return INIT_PARAMETERS_INCORRECT;
   if((StartTime=="")!=(EndTime=="") || (StartTime!="" && (Minutes(StartTime)<0 || Minutes(EndTime)<0 || StartTime==EndTime))) return INIT_PARAMETERS_INCORRECT;
   if(MQLInfoInteger(MQL_TESTER) && StartTime=="" && ServerUtcOffsetMinutes==100000) { Print("Set broker historical ServerUtcOffsetMinutes in Strategy Tester. Use Every tick based on real ticks.");return INIT_PARAMETERS_INCORRECT; }
   double min=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MIN),max=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MAX),step=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP);
   if(Lot<min || Lot>max || step<=0 || MathAbs(Lot/step-MathRound(Lot/step))>0.000001 || SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_SIZE)<=0) return INIT_PARAMETERS_INCORRECT;
   // Hash broker + symbol so GlobalVariable names fit MT5's 63-character limit.
   string identity=AccountInfoString(ACCOUNT_SERVER)+":"+_Symbol;uint hash=2166136261;
   for(int c=0;c<StringLen(identity);c++) hash=(hash^(uint)StringGetCharacter(identity,c))*16777619;
   state="HG."+IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN))+"."+IntegerToString(Magic)+"."+IntegerToString(hash);
   execution.Init(_Symbol,Magic,state);
   string seen[];
   for(int i=PositionsTotal()-1;i>=0;i--) {
      ulong ticket=PositionGetTicket(i);
      if(ticket==0 || PositionGetString(POSITION_SYMBOL)!=_Symbol || (ulong)PositionGetInteger(POSITION_MAGIC)!=Magic) continue;
      string comment=PositionGetString(POSITION_COMMENT);long k;bool buy;
      if(!strategy.Parse(comment,k,buy) || buy!=(PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY)) { Print("Unrecognized managed position ",ticket);return INIT_FAILED; }
      for(int j=0;j<ArraySize(seen);j++) if(seen[j]==comment) { Print("Duplicate existing side/level; no new orders will be sent");return INIT_FAILED; }
      int n=ArraySize(seen);ArrayResize(seen,n+1);seen[n]=comment;
   }
   if(ResetCycle) {
      if(execution.Count()>0) { Print("Cannot reset cycle with open positions");return INIT_FAILED; }
      for(int i=OrdersTotal()-1;i>=0;i--) if(OrderGetTicket(i)>0 && OrderGetString(ORDER_SYMBOL)==_Symbol && (ulong)OrderGetInteger(ORDER_MAGIC)==Magic) return INIT_FAILED;
      GlobalVariableDel(state+".anchor");GlobalVariableDel(state+".level");GlobalVariableDel(state+".equity");GlobalVariableDel(state+".halted");GlobalVariableDel(state+".closing");
   }
   anchored=GlobalVariableCheck(state+".anchor");
   if(!anchored && execution.Count()>0) { Print("Anchor missing: refusing to invent levels from slipped open prices");return INIT_FAILED; }
   if(anchored && (!GlobalVariableCheck(state+".level") || !GlobalVariableCheck(state+".equity"))) { Print("Incomplete persistent state");return INIT_FAILED; }
   strategy.Configure(anchored?GlobalVariableGet(state+".anchor"):0,StepPts,anchored?(long)GlobalVariableGet(state+".level"):0,BackfillSkipped);
   initialEquity=anchored?GlobalVariableGet(state+".equity"):AccountInfoDouble(ACCOUNT_EQUITY);
   halted=GlobalVariableCheck(state+".halted") && GlobalVariableGet(state+".halted")>0;
   closing=GlobalVariableCheck(state+".closing") && GlobalVariableGet(state+".closing")>0;
   logFile=FileOpen("US30_HedgedGrid_"+IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN))+"_"+IntegerToString(Magic)+".csv",FILE_READ|FILE_WRITE|FILE_CSV|FILE_SHARE_READ,',');
   if(logFile==INVALID_HANDLE) { Print("Cannot open CSV log");return INIT_FAILED; }
   if(FileSize(logFile)==0) FileWrite(logFile,"time","event","ticket","level","side","price","TP","spread","floating_PL","balance","equity","margin_level","open_count");
   FileSeek(logFile,0,SEEK_END);execution.Reconcile(strategy);Log("INIT");
   Print("Broker hedged margin per lot=",SymbolInfoDouble(_Symbol,SYMBOL_MARGIN_HEDGED),"; stops=",SymbolInfoInteger(_Symbol,SYMBOL_TRADE_STOPS_LEVEL),"; freeze=",SymbolInfoInteger(_Symbol,SYMBOL_TRADE_FREEZE_LEVEL));
   return INIT_SUCCEEDED;
}
void OnTick() {
   execution.Reconcile(strategy);
   if(closing) { if(execution.CloseAll() && execution.Count()==0) { closing=false;Persist();Log("CLOSED_ALL"); }return; }
   if(halted) return;
   double equity=AccountInfoDouble(ACCOUNT_EQUITY);
   if((EquityTarget>0 && equity>=EquityTarget) || (MaxDrawdownMoney>0 && anchored && initialEquity-equity>=MaxDrawdownMoney)) {
      halted=true;closing=true;ArrayResize(tasks,0);Persist();Log("RISK_STOP");execution.CloseAll();return;
   }
   if(!InsideWindow()) { ArrayResize(tasks,0);return; } // Keep existing server TP; do not close at 10:00.
   MqlTick tick;if(!SymbolInfoTick(_Symbol,tick)) return;
   if(!anchored) {
      strategy.Configure((tick.bid+tick.ask)/2,StepPts,0,BackfillSkipped);anchored=true;
      initialEquity=equity;Persist();Queue(0);Log("CYCLE_START",0,0,"",strategy.anchor);
   } else {
      long levels[];int changes=strategy.Changes(tick.bid,levels);
      if(changes<0) { Log("GAP_CAPACITY_ERROR");return; }
      if(changes>0) { Persist();for(int i=0;i<changes;i++) { Queue(levels[i]);Log("LEVEL",0,levels[i],"",tick.bid); } }
   }
   ProcessTasks();
}
void OnTradeTransaction(const MqlTradeTransaction &transaction,const MqlTradeRequest &request,const MqlTradeResult &result) {
   if(transaction.type==TRADE_TRANSACTION_REQUEST) {
      execution.RequestResult(request,result);
      long k;bool buy;
      if(request.symbol==_Symbol && request.magic==Magic && strategy.Parse(request.comment,k,buy) && (result.retcode==TRADE_RETCODE_DONE || result.retcode==TRADE_RETCODE_DONE_PARTIAL)) RemoveTask(k,buy);
   }
   if(transaction.type==TRADE_TRANSACTION_DEAL_ADD && HistoryDealSelect(transaction.deal)) {
      if(HistoryDealGetString(transaction.deal,DEAL_SYMBOL)!=_Symbol || (ulong)HistoryDealGetInteger(transaction.deal,DEAL_MAGIC)!=Magic) return;
      long k=0;bool buy=false;string comment=HistoryDealGetString(transaction.deal,DEAL_COMMENT);
      // Exit deal comments may be replaced by the broker. Resolve through the
      // entry deal's position ID, never through its fill price.
      ulong position=(ulong)HistoryDealGetInteger(transaction.deal,DEAL_POSITION_ID);
      double price=HistoryDealGetDouble(transaction.deal,DEAL_PRICE);
      bool exit=HistoryDealGetInteger(transaction.deal,DEAL_ENTRY)!=DEAL_ENTRY_IN;
      if(!strategy.Parse(comment,k,buy) && HistorySelectByPosition(position)) {
         for(int j=0;j<HistoryDealsTotal();j++) {
            ulong deal=HistoryDealGetTicket(j);
            if(HistoryDealGetInteger(deal,DEAL_ENTRY)==DEAL_ENTRY_IN && strategy.Parse(HistoryDealGetString(deal,DEAL_COMMENT),k,buy)) break;
         }
      }
      Log(exit?"CLOSE":"DEAL",transaction.position,k,buy?"BUY":"SELL",price,0);
   }
}
void OnDeinit(const int reason) { if(anchored) Persist();Log("DEINIT_"+IntegerToString(reason));if(logFile!=INVALID_HANDLE) FileClose(logFile); }