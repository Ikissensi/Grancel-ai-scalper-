//+------------------------------------------------------------------+
//| GRANCEL AI MULTI-TIMEFRAME BOT V1.0                              |
//| HTF H4/H1 bias -> MTF M15 zone -> LTF M5 confirmation            |
//| Execution: MetaTrader 5 Expert Advisor (MQL5)                    |
//+------------------------------------------------------------------+
#property strict
#property version   "1.20"
#property description "MTF EA places pending limit orders at confluence POIs: OB/FVG/IFVG."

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
input int    PendingExpiryHours         = 8;
input double MaxPOIDistanceATR           = 3.0;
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
double gPoiLow=0, gPoiHigh=0, gPoiEntry=0;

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


bool FindOBZone(int direction,double &lo,double &hi)
{
 MqlRates m[]; if(!GetRates(PERIOD_M15,ZoneLookbackBars+5,m)) return false;
 double atr=BufferValue(hM5ATR,1),market=(direction==1?SymbolInfoDouble(_Symbol,SYMBOL_ASK):SymbolInfoDouble(_Symbol,SYMBOL_BID));
 double best=DBL_MAX; bool found=false;
 for(int i=2;i<MathMin(ArraySize(m)-1,ZoneLookbackBars);i++)
 {
  bool opp=(direction==1?m[i].close<m[i].open:m[i].close>m[i].open);
  bool impulse=(direction==1?m[i-1].close>m[i-1].open:m[i-1].close<m[i-1].open);
  if(!opp||!impulse||MathAbs(m[i-1].close-m[i-1].open)<atr*0.35) continue;
  double l=m[i].low,h=m[i].high,d=MathAbs(market-(l+h)*0.5);
  if(d<best&&d<=atr*MaxPOIDistanceATR){best=d;lo=l;hi=h;found=true;}
 }
 return found;
}
bool FindFVGZone(int direction,double &lo,double &hi)
{
 MqlRates m[]; if(!GetRates(PERIOD_M15,ZoneLookbackBars+5,m)) return false;
 double market=(direction==1?SymbolInfoDouble(_Symbol,SYMBOL_ASK):SymbolInfoDouble(_Symbol,SYMBOL_BID));
 double atr=BufferValue(hM5ATR,1),best=DBL_MAX; bool found=false;
 for(int i=1;i<ArraySize(m)-2;i++)
 {
  double l=0,h=0; bool ok=false;
  if(direction==1&&m[i].low>m[i+2].high){l=m[i+2].high;h=m[i].low;ok=true;}
  if(direction==-1&&m[i].high<m[i+2].low){l=m[i].high;h=m[i+2].low;ok=true;}
  if(!ok) continue;
  bool invalid=false;
  for(int j=1;j<i;j++){if((direction==1&&m[j].close<l)||(direction==-1&&m[j].close>h)){invalid=true;break;}}
  double d=MathAbs(market-(l+h)*0.5);
  if(!invalid&&d<best&&d<=atr*MaxPOIDistanceATR){best=d;lo=l;hi=h;found=true;}
 }
 return found;
}
bool FindIFVGZone(int direction,double &lo,double &hi)
{
 MqlRates m[]; if(!GetRates(PERIOD_M15,ZoneLookbackBars+5,m)) return false;
 double market=(direction==1?SymbolInfoDouble(_Symbol,SYMBOL_ASK):SymbolInfoDouble(_Symbol,SYMBOL_BID));
 double atr=BufferValue(hM5ATR,1),best=DBL_MAX; bool found=false;
 for(int i=3;i<ArraySize(m)-2;i++)
 {
  double l=0,h=0; bool bull=false,bear=false;
  if(m[i].low>m[i+2].high){l=m[i+2].high;h=m[i].low;bull=true;}
  if(m[i].high<m[i+2].low){l=m[i].high;h=m[i+2].low;bear=true;}
  bool broken=false;
  if(direction==-1&&bull) for(int j=1;j<i;j++) if(m[j].close<l){broken=true;break;}
  if(direction==1&&bear) for(int j=1;j<i;j++) if(m[j].close>h){broken=true;break;}
  double d=MathAbs(market-(l+h)*0.5);
  if(broken&&d<best&&d<=atr*MaxPOIDistanceATR){best=d;lo=l;hi=h;found=true;}
 }
 return found;
}
int BuildPOI(int direction,string &detail)
{
 double l[3],h[3],mid[3]; bool v[3];
 v[0]=FindOBZone(direction,l[0],h[0]); v[1]=FindFVGZone(direction,l[1],h[1]); v[2]=FindIFVGZone(direction,l[2],h[2]);
 for(int i=0;i<3;i++) mid[i]=v[i]?(l[i]+h[i])*0.5:0;
 double atr=BufferValue(hM5ATR,1),best=DBL_MAX; int a=-1,b=-1;
 for(int i=0;i<3;i++) if(v[i]) for(int j=i+1;j<3;j++) if(v[j])
 {
  double d=MathAbs(mid[i]-mid[j]);
  if(d<=atr*ZoneProximityATR*2.0&&d<best){best=d;a=i;b=j;}
 }
 if(a<0) return 0;
 double sumL=l[a]+l[b],sumH=h[a]+h[b]; int count=2;
 detail=(a==0&&b==1)?"OB + FVG":((a==0&&b==2)?"OB + IFVG":"FVG + IFVG");
 for(int k=0;k<3;k++) if(k!=a&&k!=b&&v[k]&&MathAbs(mid[k]-(mid[a]+mid[b])*0.5)<=atr*ZoneProximityATR*2.0)
 {sumL+=l[k];sumH+=h[k];count++;detail+=" + third zone";}
 gPoiLow=sumL/count; gPoiHigh=sumH/count; gPoiEntry=(gPoiLow+gPoiHigh)*0.5;
 return count;
}
bool HasOurPending()
{
 for(int i=OrdersTotal()-1;i>=0;i--)
 {
  ulong ticket=OrderGetTicket(i);
  if(ticket>0&&OrderSelect(ticket)&&OrderGetString(ORDER_SYMBOL)==_Symbol&&(ulong)OrderGetInteger(ORDER_MAGIC)==MagicNumber) return true;
 }
 return false;
}
int EntryScore(int bias,string &reason)
{
 MqlRates r[]; if(!GetRates(PERIOD_M5,15,r)){reason="Waiting for M5 history";return 0;}
 double atr=BufferValue(hM5ATR,1); if(atr==EMPTY_VALUE||atr<=0){reason="Waiting for ATR";return 0;}
 double priorLow=r[2].low,priorHigh=r[2].high;
 for(int i=2;i<=9;i++){priorLow=MathMin(priorLow,r[i].low);priorHigh=MathMax(priorHigh,r[i].high);}
 bool bull=(r[1].close>r[1].open&&r[1].close>r[2].high);
 bool bear=(r[1].close<r[1].open&&r[1].close<r[2].low);
 bool sellSweep=(r[1].low<priorLow&&r[1].close>priorLow);
 bool buySweep=(r[1].high>priorHigh&&r[1].close<priorHigh);
 // Require a recent directional M5 displacement, but place the limit before price retests the POI.
 bool recentDisplacement=false;
 for(int k=1;k<=3;k++)
 {
  if(bias==1 && r[k].close>r[k].open && MathAbs(r[k].close-r[k].open)>=atr*0.35) recentDisplacement=true;
  if(bias==-1 && r[k].close<r[k].open && MathAbs(r[k].close-r[k].open)>=atr*0.35) recentDisplacement=true;
 }
 if(!recentDisplacement){reason="Waiting for directional M5 displacement";return 0;}
 if(MathAbs(r[1].close-r[1].open)>atr*2.5){reason="Confirmation candle too extended";return 0;}
 string zones=""; int n=BuildPOI(bias,zones);
 if(n<MinZoneConfluences){reason="No POI cluster: need at least "+(string)MinZoneConfluences+" aligned zones";return 0;}
 reason=(bias==1?"Bullish":"Bearish")+" MTF + sweep; POI "+zones+" ("+(string)n+"/3)";
 return MathMin(55+n*15,100);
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
 if(!EnableLiveTrading||DailyLossLocked()||tradesToday>=MaxTradesPerDay||HasOurPosition()||HasOurPending()) return;
 if(SymbolInfoInteger(_Symbol,SYMBOL_SPREAD)>MaxSpreadPoints) return;
 int htf=HTFBias(),mtf=MTFBias(); if(htf==0||htf!=mtf) return;
 string why=""; int score=EntryScore(htf,why);
 Comment("GRANCEL AI MTF V1.2\\nHTF: ",htf>0?"BULLISH":"BEARISH"," | MTF: ",mtf>0?"BULLISH":"BEARISH",
 "\\nPOI score: ",score,"/100\\n",why,"\\nZone: ",DoubleToString(gPoiLow,_Digits)," - ",DoubleToString(gPoiHigh,_Digits));
 if(score<MinSignalScore||gPoiEntry<=0) return;
 double atr=BufferValue(hM5ATR,1),bid=SymbolInfoDouble(_Symbol,SYMBOL_BID),ask=SymbolInfoDouble(_Symbol,SYMBOL_ASK);
 double dist=atr*ATR_SL_Multiplier,entry=NormalizeDouble(gPoiEntry,_Digits);
 if(dist<=0) return;
 if(htf==1&&entry>=ask){Print("Buy-limit POI is not below Ask; waiting.");return;}
 if(htf==-1&&entry<=bid){Print("Sell-limit POI is not above Bid; waiting.");return;}
 double sl,tp; bool ok=false;
 trade.SetExpertMagicNumber(MagicNumber);trade.SetDeviationInPoints(SlippagePoints);
 datetime expiry=TimeCurrent()+PendingExpiryHours*3600;
 if(htf==1){sl=NormalizeDouble(entry-dist,_Digits);tp=NormalizeDouble(entry+dist*RiskReward,_Digits);
  ok=trade.BuyLimit(FixedLot,entry,_Symbol,sl,tp,ORDER_TIME_SPECIFIED,expiry,"GRANCEL POI BUY LIMIT");}
 else{sl=NormalizeDouble(entry+dist,_Digits);tp=NormalizeDouble(entry-dist*RiskReward,_Digits);
  ok=trade.SellLimit(FixedLot,entry,_Symbol,sl,tp,ORDER_TIME_SPECIFIED,expiry,"GRANCEL POI SELL LIMIT");}
 if(ok){tradesToday++;Print("POI pending limit placed at ",entry,"; ",why);}
 else Print("Pending limit failed: ",trade.ResultRetcode()," ",trade.ResultRetcodeDescription());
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
   Print("GRANCEL AI MTF V1.2 initialized on ",_Symbol);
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
