//+------------------------------------------------------------------+
//| GRANCEL AI MULTI-TIMEFRAME BOT V1.0                              |
//| HTF H4/H1 bias -> MTF M15 zone -> LTF M5 confirmation            |
//| Execution: MetaTrader 5 Expert Advisor (MQL5)                    |
//+------------------------------------------------------------------+
#property strict
#property version   "1.10"
#property description "MTF EA with Order Block, FVG, IFVG and liquidity sweep confluence."

#include <Trade/Trade.mqh>
CTrade trade;

input bool   EnableLiveTrading       = true;
input double FixedLot                = 0.01;
input ulong  MagicNumber             = 28112026;
input int    MaxSpreadPoints         = 120;
input double RiskReward               = 2.0;
input double ATR_SL_Multiplier        = 1.5;
input double MaxDailyLossPercent      = 2.0;
input int    MinSignalScore           = 80;
input int    MinZoneConfluences        = 2;
input int    ZoneLookbackBars          = 30;
input double ZoneProximityATR          = 0.35;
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
// Zone proximity helper
bool NearZone(double price,double low,double high,double tolerance)
{
   if(low>high) { double x=low; low=high; high=x; }
   return price>=low-tolerance && price<=high+tolerance;
}

// M15 Order Block: final opposite candle before directional displacement.
bool HasOrderBlock(int direction,double price,double tolerance)
{
   MqlRates m[];
   if(!GetRates(PERIOD_M15,ZoneLookbackBars+5,m)) return false;
   double atr=BufferValue(hM5ATR,1);
   if(atr==EMPTY_VALUE || atr<=0) return false;
   for(int i=2;i<MathMin(ArraySize(m)-1,ZoneLookbackBars);i++)
   {
      bool opposite=(direction==1 ? m[i].close<m[i].open : m[i].close>m[i].open);
      if(!opposite) continue;
      double impulse=MathAbs(m[i-1].close-m[i-1].open);
      bool displacement=(direction==1 ? m[i-1].close>m[i-1].open : m[i-1].close<m[i-1].open);
      if(impulse<atr*0.35 || !displacement) continue;
      if(NearZone(price,m[i].low,m[i].high,tolerance)) return true;
   }
   return false;
}

// M15 FVG: unmitigated three-candle imbalance.
bool HasFVG(int direction,double price,double tolerance)
{
   MqlRates m[];
   if(!GetRates(PERIOD_M15,ZoneLookbackBars+5,m)) return false;
   int n=ArraySize(m);
   for(int i=1;i<n-2;i++)
   {
      double lo=0,hi=0; bool found=false;
      if(direction==1 && m[i].low>m[i+2].high) { lo=m[i+2].high; hi=m[i].low; found=true; }
      if(direction==-1 && m[i].high<m[i+2].low) { lo=m[i].high; hi=m[i+2].low; found=true; }
      if(!found || !NearZone(price,lo,hi,tolerance)) continue;
      bool invalid=false;
      for(int j=1;j<i;j++)
      {
         if(direction==1 && m[j].close<lo) { invalid=true; break; }
         if(direction==-1 && m[j].close>hi) { invalid=true; break; }
      }
      if(!invalid) return true;
   }
   return false;
}

// IFVG: old FVG is broken by a close through it, then retested as resistance/support.
bool HasIFVG(int direction,double price,double tolerance)
{
   MqlRates m[];
   if(!GetRates(PERIOD_M15,ZoneLookbackBars+5,m)) return false;
   int n=ArraySize(m);
   for(int i=3;i<n-2;i++)
   {
      double lo=0,hi=0; bool bullGap=false,bearGap=false;
      if(m[i].low>m[i+2].high) { lo=m[i+2].high; hi=m[i].low; bullGap=true; }
      if(m[i].high<m[i+2].low) { lo=m[i].high; hi=m[i+2].low; bearGap=true; }
      if(direction==-1 && bullGap)
      {
         bool broken=false;
         for(int j=1;j<i;j++) if(m[j].close<lo) { broken=true; break; }
         if(broken && NearZone(price,lo,hi,tolerance)) return true;
      }
      if(direction==1 && bearGap)
      {
         bool broken=false;
         for(int j=1;j<i;j++) if(m[j].close>hi) { broken=true; break; }
         if(broken && NearZone(price,lo,hi,tolerance)) return true;
      }
   }
   return false;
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

   bool sweepConfirm=(bias==1 && sellSideSweep && bullishCandle) ||
                     (bias==-1 && buySideSweep && bearishCandle);
   if(!sweepConfirm) { reason="Waiting for liquidity sweep + M5 confirmation"; return 0; }

   double price=(bias==1 ? SymbolInfoDouble(_Symbol,SYMBOL_ASK) : SymbolInfoDouble(_Symbol,SYMBOL_BID));
   int hATR15=iATR(_Symbol,PERIOD_M15,14);
   double a15[]; ArraySetAsSeries(a15,true);
   double atr15=0;
   if(hATR15!=INVALID_HANDLE)
   {
      if(CopyBuffer(hATR15,0,1,1,a15)==1) atr15=a15[0];
      IndicatorRelease(hATR15);
   }
   if(atr15<=0) atr15=atr;
   double tolerance=atr15*ZoneProximityATR;
   bool ob=HasOrderBlock(bias,price,tolerance);
   bool fvg=HasFVG(bias,price,tolerance);
   bool ifvg=HasIFVG(bias,price,tolerance);
   int confluences=(ob?1:0)+(fvg?1:0)+(ifvg?1:0);

   if(MathAbs(r[1].close-r[1].open)>atr*2.5) { reason="Confirmation candle too extended"; return 0; }
   if(confluences<MinZoneConfluences)
   {
      reason="Not enough confluence: OB="+(ob?"YES":"NO")+
             " FVG="+(fvg?"YES":"NO")+" IFVG="+(ifvg?"YES":"NO")+
             " | Need "+(string)MinZoneConfluences+"/3";
      return 0;
   }
   int score=55+confluences*15;
   reason=(bias==1?"Bullish":"Bearish")+" MTF + liquidity sweep; OB="+(ob?"YES":"NO")+
          " FVG="+(fvg?"YES":"NO")+" IFVG="+(ifvg?"YES":"NO")+
          " | Confluence "+(string)confluences+"/3";
   return MathMin(score,100);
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
   Comment("GRANCEL AI MTF V1.1\nHTF bias: ",htf>0?"BULLISH":"BEARISH",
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
      ok=trade.Buy(FixedLot,_Symbol,0,sl,tp,"GRANCEL MTF V1.1 BUY");
   }
   else
   {
      double sl=NormalizeDouble(bid+slDist,_Digits);
      double tp=NormalizeDouble(bid-slDist*RiskReward,_Digits);
      ok=trade.Sell(FixedLot,_Symbol,0,sl,tp,"GRANCEL MTF V1.1 SELL");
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
