//+------------------------------------------------------------------+
//| GRANCEL AI MULTI-TIMEFRAME BOT V1.0                              |
//| HTF H4/H1 bias -> MTF M15 zone -> LTF M5 confirmation            |
//| Execution: MetaTrader 5 Expert Advisor (MQL5)                    |
//+------------------------------------------------------------------+
#property strict
#property version   "1.00"
#property description "Multi-timeframe EMA bias, liquidity sweep and candle confirmation EA."

#include <Trade/Trade.mqh>
CTrade trade;

input bool   EnableLiveTrading       = true;
input double FixedLot                = 0.01;
input ulong  MagicNumber             = 28112026;
input int    MaxSpreadPoints         = 120;
input double RiskReward               = 2.0;
input double ATR_SL_Multiplier        = 1.5;
input double MaxDailyLossPercent      = 2.0;
input int    MinSignalScore           = 75;
input int    MaxTradesPerDay          = 3;
input int    SlippagePoints           = 20;
input bool   UseBreakEven             = true;
input double BreakEvenAtR             = 1.0;

int hH4Fast=INVALID_HANDLE, hH4Slow=INVALID_HANDLE;
int hH1Fast=INVALID_HANDLE, hH1Slow=INVALID_HANDLE;
int hM15Fast=INVALID_HANDLE, hM15Slow=INVALID_HANDLE;
int hM5ATR=INVALID_HANDLE;
datetime lastM5Bar=0;
double dayStartEquity=0;
int tradesToday=0;
int dayKey=0;

int DateKey(datetime t)
{
   MqlDateTime d; TimeToStruct(t,d);
   return d.year*10000+d.mon*100+d.day;
}
string DayKeyName()
{
   return "GRANCEL_MTF_"+(string)AccountInfoInteger(ACCOUNT_LOGIN)+"_"+_Symbol+"_"+(string)DateKey(TimeCurrent());
}
void LoadDailyState()
{
   int k=DateKey(TimeCurrent());
   if(k!=dayKey)
   {
      dayKey=k;
      string name=DayKeyName();
      if(GlobalVariableCheck(name)) dayStartEquity=GlobalVariableGet(name);
      else { dayStartEquity=AccountInfoDouble(ACCOUNT_EQUITY); GlobalVariableSet(name,dayStartEquity); }
      tradesToday=0;
   }
}
bool DailyLossLocked()
{
   LoadDailyState();
   if(dayStartEquity<=0) return false;
   double loss=(dayStartEquity-AccountInfoDouble(ACCOUNT_EQUITY))/dayStartEquity*100.0;
   return loss>=MaxDailyLossPercent;
}
double BufferValue(int handle,int shift)
{
   double a[];
   ArraySetAsSeries(a,true);
   if(handle==INVALID_HANDLE || CopyBuffer(handle,0,shift,1,a)!=1) return EMPTY_VALUE;
   return a[0];
}
bool GetRates(ENUM_TIMEFRAMES tf,int count,MqlRates &r[])
{
   ArraySetAsSeries(r,true);
   return CopyRates(_Symbol,tf,0,count,r)>=count;
}
bool NewM5Bar()
{
   datetime t=iTime(_Symbol,PERIOD_M5,0);
   if(t==0 || t==lastM5Bar) return false;
   lastM5Bar=t; return true;
}
int HTFBias()
{
   double h4f=BufferValue(hH4Fast,1), h4s=BufferValue(hH4Slow,1);
   double h1f=BufferValue(hH1Fast,1), h1s=BufferValue(hH1Slow,1);
   if(h4f==EMPTY_VALUE || h4s==EMPTY_VALUE || h1f==EMPTY_VALUE || h1s==EMPTY_VALUE) return 0;
   if(h4f>h4s && h1f>h1s) return 1;
   if(h4f<h4s && h1f<h1s) return -1;
   return 0;
}
int MTFBias()
{
   double f=BufferValue(hM15Fast,1), s=BufferValue(hM15Slow,1);
   if(f==EMPTY_VALUE || s==EMPTY_VALUE) return 0;
   if(f>s) return 1;
   if(f<s) return -1;
   return 0;
}
int EntryScore(int bias,string &reason)
{
   MqlRates r[];
   if(!GetRates(PERIOD_M5,15,r)) { reason="Waiting for M5 history"; return 0; }
   double atr=BufferValue(hM5ATR,1);
   if(atr==EMPTY_VALUE || atr<=0) { reason="Waiting for ATR"; return 0; }

   // A sweep of the previous 8-bar range followed by a close back inside.
   double priorLow=r[2].low, priorHigh=r[2].high;
   for(int i=2;i<=9;i++)
   {
      priorLow=MathMin(priorLow,r[i].low);
      priorHigh=MathMax(priorHigh,r[i].high);
   }
   bool bullishCandle=(r[1].close>r[1].open && r[1].close>r[2].high);
   bool bearishCandle=(r[1].close<r[1].open && r[1].close<r[2].low);
   bool sellSideSweep=(r[1].low<priorLow && r[1].close>priorLow);
   bool buySideSweep=(r[1].high>priorHigh && r[1].close<priorHigh);

   int score=0;
   if(bias==1 && sellSideSweep && bullishCandle) { score=85; reason="Bullish HTF/MTF + sell-side sweep + bullish displacement"; }
   else if(bias==-1 && buySideSweep && bearishCandle) { score=85; reason="Bearish HTF/MTF + buy-side sweep + bearish displacement"; }
   else { reason="No complete sweep and confirmation"; return 0; }

   // Avoid chasing an unusually extended candle.
   if(MathAbs(r[1].close-r[1].open)>atr*2.5) { reason="Confirmation candle too extended"; return 0; }
   return score;
}
bool HasOurPosition()
{
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i);
      if(ticket>0 && PositionSelectByTicket(ticket))
         if(PositionGetString(POSITION_SYMBOL)==_Symbol &&
            (ulong)PositionGetInteger(POSITION_MAGIC)==MagicNumber) return true;
   }
   return false;
}
void ManageBreakEven()
{
   if(!UseBreakEven) return;
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i);
      if(ticket==0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL)!=_Symbol ||
         (ulong)PositionGetInteger(POSITION_MAGIC)!=MagicNumber) continue;
      long type=PositionGetInteger(POSITION_TYPE);
      double entry=PositionGetDouble(POSITION_PRICE_OPEN);
      double sl=PositionGetDouble(POSITION_SL);
      double tp=PositionGetDouble(POSITION_TP);
      double risk=MathAbs(entry-sl);
      if(risk<=0) continue;
      double bid=SymbolInfoDouble(_Symbol,SYMBOL_BID);
      double ask=SymbolInfoDouble(_Symbol,SYMBOL_ASK);
      if(type==POSITION_TYPE_BUY && bid>=entry+risk*BreakEvenAtR && sl<entry)
         trade.PositionModify(_Symbol,NormalizeDouble(entry,_Digits),tp);
      if(type==POSITION_TYPE_SELL && ask<=entry-risk*BreakEvenAtR && sl>entry)
         trade.PositionModify(_Symbol,NormalizeDouble(entry,_Digits),tp);
   }
}
void TryEntry()
{
   if(!EnableLiveTrading || DailyLossLocked() || tradesToday>=MaxTradesPerDay || HasOurPosition()) return;
   long spread=SymbolInfoInteger(_Symbol,SYMBOL_SPREAD);
   if(spread>MaxSpreadPoints) return;

   int htf=HTFBias(), mtf=MTFBias();
   if(htf==0 || htf!=mtf) return;
   string why="";
   int score=EntryScore(htf,why);
   Comment("GRANCEL AI MTF V1.0\nHTF bias: ",htf>0?"BULLISH":"BEARISH",
           "\nMTF bias: ",mtf>0?"BULLISH":"BEARISH",
           "\nSignal score: ",score,"/100\n",why,
           "\nTrades today: ",tradesToday,"/",MaxTradesPerDay);
   if(score<MinSignalScore) return;

   double atr=BufferValue(hM5ATR,1);
   double ask=SymbolInfoDouble(_Symbol,SYMBOL_ASK);
   double bid=SymbolInfoDouble(_Symbol,SYMBOL_BID);
   double slDist=atr*ATR_SL_Multiplier;
   if(slDist<=0) return;
   trade.SetExpertMagicNumber(MagicNumber);
   trade.SetDeviationInPoints(SlippagePoints);
   bool ok=false;
   if(htf==1)
   {
      double sl=NormalizeDouble(ask-slDist,_Digits);
      double tp=NormalizeDouble(ask+slDist*RiskReward,_Digits);
      ok=trade.Buy(FixedLot,_Symbol,0,sl,tp,"GRANCEL MTF BUY");
   }
   else
   {
      double sl=NormalizeDouble(bid+slDist,_Digits);
      double tp=NormalizeDouble(bid-slDist*RiskReward,_Digits);
      ok=trade.Sell(FixedLot,_Symbol,0,sl,tp,"GRANCEL MTF SELL");
   }
   if(ok) tradesToday++;
   else Print("GRANCEL order failed: ",trade.ResultRetcode()," ",trade.ResultRetcodeDescription());
}
int OnInit()
{
   hH4Fast=iMA(_Symbol,PERIOD_H4,50,0,MODE_EMA,PRICE_CLOSE);
   hH4Slow=iMA(_Symbol,PERIOD_H4,200,0,MODE_EMA,PRICE_CLOSE);
   hH1Fast=iMA(_Symbol,PERIOD_H1,50,0,MODE_EMA,PRICE_CLOSE);
   hH1Slow=iMA(_Symbol,PERIOD_H1,200,0,MODE_EMA,PRICE_CLOSE);
   hM15Fast=iMA(_Symbol,PERIOD_M15,20,0,MODE_EMA,PRICE_CLOSE);
   hM15Slow=iMA(_Symbol,PERIOD_M15,50,0,MODE_EMA,PRICE_CLOSE);
   hM5ATR=iATR(_Symbol,PERIOD_M5,14);
   if(hH4Fast==INVALID_HANDLE || hH4Slow==INVALID_HANDLE ||
      hH1Fast==INVALID_HANDLE || hH1Slow==INVALID_HANDLE ||
      hM15Fast==INVALID_HANDLE || hM15Slow==INVALID_HANDLE ||
      hM5ATR==INVALID_HANDLE) return INIT_FAILED;
   trade.SetExpertMagicNumber(MagicNumber);
   LoadDailyState();
   EventSetTimer(2);
   Print("GRANCEL AI MTF V1.0 initialized on ",_Symbol);
   return INIT_SUCCEEDED;
}
void OnDeinit(const int reason)
{
   EventKillTimer();
   IndicatorRelease(hH4Fast); IndicatorRelease(hH4Slow);
   IndicatorRelease(hH1Fast); IndicatorRelease(hH1Slow);
   IndicatorRelease(hM15Fast); IndicatorRelease(hM15Slow);
   IndicatorRelease(hM5ATR);
   Comment("");
}
void OnTimer()
{
   LoadDailyState();
   ManageBreakEven();
   if(NewM5Bar()) TryEntry();
}
void OnTick()
{
   ManageBreakEven();
}
