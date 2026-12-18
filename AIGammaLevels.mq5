//+------------------------------------------------------------------+
//|                                                   AIGammaLevels  |
//| Educational price-action estimates for MetaTrader 5             |
//+------------------------------------------------------------------+
#property copyright "AI Gamma Levels"
#property version   "1.10"
#property description "Price-action estimates for gamma flip, call wall and put wall; not options-chain GEX."
#property indicator_chart_window
#property indicator_buffers 3
#property indicator_plots   3

#property indicator_label1  "Gamma Flip (VWAP proxy)"
#property indicator_type1   DRAW_LINE
#property indicator_color1  clrOrange
#property indicator_style1  STYLE_DOT
#property indicator_width1  2

#property indicator_label2  "Call Wall (estimate)"
#property indicator_type2   DRAW_LINE
#property indicator_color2  clrRed
#property indicator_width2  2

#property indicator_label3  "Put Wall (estimate)"
#property indicator_type3   DRAW_LINE
#property indicator_color3  clrLime
#property indicator_width3  2

input bool   ShowGammaFlip   = true;       // Show Gamma Flip estimate
input bool   ShowCallWall    = true;       // Show Call Wall estimate
input bool   ShowPutSupport  = true;       // Show Put Wall estimate
input bool   ShowZone        = true;       // Show estimated trading zone
input int    LookbackBars    = 20;         // Rolling high/low lookback
input double VolMultiplier   = 1.5;        // ATR multiplier for wall estimates
input bool   ShowAISignal    = true;       // Show heuristic signal
input int    AIConfThreshold = 70;         // Minimum heuristic confidence (%)
input color  GammaFlipColor  = clrOrange;  // Gamma Flip color
input color  CallWallColor   = clrRed;     // Call Wall color
input color  PutSupportColor = clrLime;    // Put Wall color
input color  ZoneColor       = clrDodgerBlue; // Zone color

#define ATR_PERIOD 14
#define RSI_PERIOD 9
#define EMA_PERIOD 5

double GammaFlipBuffer[];
double CallWallBuffer[];
double PutSupportBuffer[];

int g_atrHandle = INVALID_HANDLE;
int g_rsiHandle = INVALID_HANDLE;

bool   g_hasAISignal = false;
bool   g_aiBuy       = false;
double g_aiConf      = 0.0;
double g_aiEntry     = 0.0;
double g_aiStop      = 0.0;
double g_aiTarget    = 0.0;

//+------------------------------------------------------------------+
int OnInit()
{
   if(LookbackBars < 1 || VolMultiplier < 0.0 ||
      AIConfThreshold < 0 || AIConfThreshold > 100)
   {
      Print("AIGammaLevels: invalid input parameter.");
      return INIT_PARAMETERS_INCORRECT;
   }

   if(!SetIndexBuffer(0, GammaFlipBuffer, INDICATOR_DATA) ||
      !SetIndexBuffer(1, CallWallBuffer, INDICATOR_DATA) ||
      !SetIndexBuffer(2, PutSupportBuffer, INDICATOR_DATA))
   {
      Print("AIGammaLevels: failed to bind indicator buffers.");
      return INIT_FAILED;
   }

   ArraySetAsSeries(GammaFlipBuffer, false);
   ArraySetAsSeries(CallWallBuffer, false);
   ArraySetAsSeries(PutSupportBuffer, false);

   PlotIndexSetDouble(0, PLOT_EMPTY_VALUE, EMPTY_VALUE);
   PlotIndexSetDouble(1, PLOT_EMPTY_VALUE, EMPTY_VALUE);
   PlotIndexSetDouble(2, PLOT_EMPTY_VALUE, EMPTY_VALUE);
   PlotIndexSetInteger(0, PLOT_LINE_COLOR, GammaFlipColor);
   PlotIndexSetInteger(1, PLOT_LINE_COLOR, CallWallColor);
   PlotIndexSetInteger(2, PLOT_LINE_COLOR, PutSupportColor);

   if(!ShowGammaFlip)
      PlotIndexSetInteger(0, PLOT_DRAW_TYPE, DRAW_NONE);
   if(!ShowCallWall)
      PlotIndexSetInteger(1, PLOT_DRAW_TYPE, DRAW_NONE);
   if(!ShowPutSupport)
      PlotIndexSetInteger(2, PLOT_DRAW_TYPE, DRAW_NONE);

   g_atrHandle = iATR(_Symbol, _Period, ATR_PERIOD);
   g_rsiHandle = iRSI(_Symbol, _Period, RSI_PERIOD, PRICE_CLOSE);
   if(g_atrHandle == INVALID_HANDLE || g_rsiHandle == INVALID_HANDLE)
   {
      Print("AIGammaLevels: failed to create ATR or RSI handle.");
      if(g_atrHandle != INVALID_HANDLE)
         IndicatorRelease(g_atrHandle);
      if(g_rsiHandle != INVALID_HANDLE)
         IndicatorRelease(g_rsiHandle);
      g_atrHandle = INVALID_HANDLE;
      g_rsiHandle = INVALID_HANDLE;
      return INIT_FAILED;
   }

   IndicatorSetString(INDICATOR_SHORTNAME, "Gamma Levels (price-action estimates)");
   IndicatorSetInteger(INDICATOR_DIGITS, _Digits);
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   if(g_atrHandle != INVALID_HANDLE)
      IndicatorRelease(g_atrHandle);
   if(g_rsiHandle != INVALID_HANDLE)
      IndicatorRelease(g_rsiHandle);

   ObjectsDeleteAll(0, "AIGamma_");
   ChartRedraw();
}

//+------------------------------------------------------------------+
int OnCalculate(const int rates_total,
                const int prev_calculated,
                const datetime &time[],
                const double &open[],
                const double &high[],
                const double &low[],
                const double &close[],
                const long &tick_volume[],
                const long &volume[],
                const int &spread[])
{
   // The calculations below use chronological (oldest-to-newest) indexing.
   ArraySetAsSeries(time, false);
   ArraySetAsSeries(open, false);
   ArraySetAsSeries(high, false);
   ArraySetAsSeries(low, false);
   ArraySetAsSeries(close, false);
   ArraySetAsSeries(tick_volume, false);
   ArraySetAsSeries(volume, false);
   ArraySetAsSeries(spread, false);

   const int firstRawBar = (int)MathMax(LookbackBars - 1, ATR_PERIOD);
   const int seedEnd = firstRawBar + EMA_PERIOD - 1;
   if(rates_total <= seedEnd)
      return 0;

   double atrBuf[];
   double rsiBuf[];
   ArrayResize(atrBuf, rates_total);
   ArrayResize(rsiBuf, rates_total);
   ArraySetAsSeries(atrBuf, false);
   ArraySetAsSeries(rsiBuf, false);

   if(CopyBuffer(g_atrHandle, 0, 0, rates_total, atrBuf) != rates_total ||
      CopyBuffer(g_rsiHandle, 0, 0, rates_total, rsiBuf) != rates_total)
      return prev_calculated;

   double vwapBuf[];
   ArrayResize(vwapBuf, rates_total);
   ArraySetAsSeries(vwapBuf, false);

   double cumTPV = 0.0;
   double cumVol = 0.0;
   int previousDayKey = -1;
   for(int i = 0; i < rates_total; i++)
   {
      MqlDateTime dt;
      TimeToStruct(time[i], dt);
      const int dayKey = dt.year * 1000 + dt.day_of_year;
      if(dayKey != previousDayKey)
      {
         cumTPV = 0.0;
         cumVol = 0.0;
         previousDayKey = dayKey;
      }

      const double typicalPrice = (high[i] + low[i] + close[i]) / 3.0;
      const double barVolume = (double)tick_volume[i];
      cumTPV += typicalPrice * barVolume;
      cumVol += barVolume;
      vwapBuf[i] = (cumVol > 0.0) ? cumTPV / cumVol : close[i];
   }

   const bool fullRecalculation =
      (prev_calculated <= 0 || prev_calculated > rates_total ||
       prev_calculated <= seedEnd);
   int startBar;
   double emaGamma;
   double emaCall;
   double emaPut;

   if(fullRecalculation)
   {
      ArrayInitialize(GammaFlipBuffer, EMPTY_VALUE);
      ArrayInitialize(CallWallBuffer, EMPTY_VALUE);
      ArrayInitialize(PutSupportBuffer, EMPTY_VALUE);

      double sumGamma = 0.0;
      double sumCall = 0.0;
      double sumPut = 0.0;
      for(int i = firstRawBar; i <= seedEnd; i++)
      {
         double highestHigh = high[i];
         double lowestLow = low[i];
         const int lookStart = (int)MathMax(0, i - LookbackBars + 1);
         for(int j = lookStart; j <= i; j++)
         {
            highestHigh = MathMax(highestHigh, high[j]);
            lowestLow = MathMin(lowestLow, low[j]);
         }
         sumGamma += vwapBuf[i];
         sumCall += highestHigh + atrBuf[i] * VolMultiplier;
         sumPut += lowestLow - atrBuf[i] * VolMultiplier;
      }

      emaGamma = sumGamma / EMA_PERIOD;
      emaCall = sumCall / EMA_PERIOD;
      emaPut = sumPut / EMA_PERIOD;
      GammaFlipBuffer[seedEnd] = emaGamma;
      CallWallBuffer[seedEnd] = emaCall;
      PutSupportBuffer[seedEnd] = emaPut;
      startBar = seedEnd + 1;
   }
   else
   {
      startBar = (int)MathMax(seedEnd + 1, prev_calculated - 1);
      emaGamma = GammaFlipBuffer[startBar - 1];
      emaCall = CallWallBuffer[startBar - 1];
      emaPut = PutSupportBuffer[startBar - 1];
   }

   const double emaK = 2.0 / (EMA_PERIOD + 1.0);
   for(int i = startBar; i < rates_total; i++)
   {
      double highestHigh = high[i];
      double lowestLow = low[i];
      const int lookStart = (int)MathMax(0, i - LookbackBars + 1);
      for(int j = lookStart; j <= i; j++)
      {
         highestHigh = MathMax(highestHigh, high[j]);
         lowestLow = MathMin(lowestLow, low[j]);
      }

      const double rawGamma = vwapBuf[i];
      const double rawCall = highestHigh + atrBuf[i] * VolMultiplier;
      const double rawPut = lowestLow - atrBuf[i] * VolMultiplier;
      emaGamma = rawGamma * emaK + emaGamma * (1.0 - emaK);
      emaCall = rawCall * emaK + emaCall * (1.0 - emaK);
      emaPut = rawPut * emaK + emaPut * (1.0 - emaK);

      GammaFlipBuffer[i] = emaGamma;
      CallWallBuffer[i] = emaCall;
      PutSupportBuffer[i] = emaPut;
   }

   UpdateSignal(rates_total, close, high, low, tick_volume, rsiBuf);
   DrawObjects(rates_total, time, close, high, low);
   return rates_total;
}

//+------------------------------------------------------------------+
void UpdateSignal(const int rates_total,
                  const double &close[],
                  const double &high[],
                  const double &low[],
                  const long &tick_volume[],
                  const double &rsiBuf[])
{
   g_hasAISignal = false;
   if(!ShowAISignal || rates_total < 2)
      return;

   const int last = rates_total - 1;
   const double cls = close[last];
   if(cls == 0.0)
      return;

   const double gammaFlip = GammaFlipBuffer[last];
   const double callWall = CallWallBuffer[last];
   const double putSupport = PutSupportBuffer[last];
   if(gammaFlip == EMPTY_VALUE || callWall == EMPTY_VALUE ||
      putSupport == EMPTY_VALUE)
      return;

   const bool aboveGamma = cls > gammaFlip;
   const bool belowGamma = cls < gammaFlip;
   const bool nearPutSupport =
      (MathAbs(putSupport) > 0.0 &&
       MathAbs(cls - putSupport) / MathAbs(putSupport) <= 0.005);
   const bool nearCallWall =
      (MathAbs(callWall) > 0.0 &&
       MathAbs(cls - callWall) / MathAbs(callWall) <= 0.005);

   double volumeSum = 0.0;
   int volumeCount = 0;
   for(int i = (int)MathMax(0, last - 20); i < last; i++)
   {
      volumeSum += (double)tick_volume[i];
      volumeCount++;
   }
   const double averageVolume =
      (volumeCount > 0) ? volumeSum / volumeCount : 0.0;
   const bool volumeSpike =
      (averageVolume > 0.0 && (double)tick_volume[last] > averageVolume * 1.4);

   const double rsi = rsiBuf[last];
   const bool oversold = rsi < 35.0;
   const bool overbought = rsi > 65.0;
   const double rangePct = (high[last] - low[last]) / MathAbs(cls);

   double confidence = 50.0;
   if(aboveGamma && nearPutSupport && oversold)
      confidence += 20.0;
   if(belowGamma && nearCallWall && overbought)
      confidence += 20.0;
   if(volumeSpike)
      confidence += 10.0;
   confidence += (rangePct > 0.004) ? 5.0 : -10.0;
   confidence = MathMin(95.0, MathMax(50.0, confidence));

   const bool buySignal =
      aboveGamma && nearPutSupport && oversold && volumeSpike;
   const bool sellSignal =
      belowGamma && nearCallWall && overbought && volumeSpike;
   if((buySignal || sellSignal) && confidence >= AIConfThreshold)
   {
      g_hasAISignal = true;
      g_aiBuy = buySignal;
      g_aiConf = confidence;
      g_aiEntry = cls;
      g_aiStop = buySignal ? putSupport * 0.995 : callWall * 1.005;
      g_aiTarget = buySignal ? callWall * 0.99 : putSupport * 1.01;
   }
}

//+------------------------------------------------------------------+
void DrawObjects(const int rates_total,
                 const datetime &time[],
                 const double &close[],
                 const double &high[],
                 const double &low[])
{
   const int last = rates_total - 1;
   if(last < 0)
      return;

   const double gammaFlip = GammaFlipBuffer[last];
   const double callWall = CallWallBuffer[last];
   const double putSupport = PutSupportBuffer[last];
   const double cls = close[last];
   const datetime barTime = time[last];
   const int secondsPerBar = (int)MathMax(1, PeriodSeconds(_Period));
   const datetime leftTime = time[(int)MathMax(0, last - 30)];
   const datetime rightTime =
      (datetime)((long)barTime + (long)secondsPerBar * 20);

   const string zoneName = "AIGamma_Zone";
   if(ShowZone && callWall != EMPTY_VALUE && putSupport != EMPTY_VALUE)
   {
      if(ObjectFind(0, zoneName) < 0)
         ObjectCreate(0, zoneName, OBJ_RECTANGLE, 0, leftTime, callWall,
                      rightTime, putSupport);
      else
      {
         ObjectMove(0, zoneName, 0, leftTime, callWall);
         ObjectMove(0, zoneName, 1, rightTime, putSupport);
      }
      ObjectSetInteger(0, zoneName, OBJPROP_COLOR, ZoneColor);
      ObjectSetInteger(0, zoneName, OBJPROP_FILL, true);
      ObjectSetInteger(0, zoneName, OBJPROP_BACK, true);
      ObjectSetInteger(0, zoneName, OBJPROP_SELECTABLE, false);
   }
   else
      ObjectDelete(0, zoneName);

   if(gammaFlip != EMPTY_VALUE && cls != 0.0)
   {
      if(ShowGammaFlip)
      {
         const double distance =
            MathAbs((cls - gammaFlip) / MathAbs(cls)) * 100.0;
         DrawLabel("AIGamma_FlipLbl", barTime, gammaFlip,
                   "Gamma Flip (VWAP proxy)\n" +
                   DoubleToString(gammaFlip, _Digits) + "\n" +
                   DoubleToString(distance, 1) + "% away",
                   GammaFlipColor, ANCHOR_LEFT);
      }
      else
         ObjectDelete(0, "AIGamma_FlipLbl");

      if(ShowCallWall && callWall != EMPTY_VALUE)
      {
         const double distance = ((callWall - cls) / MathAbs(cls)) * 100.0;
         DrawLabel("AIGamma_CallLbl", barTime, callWall,
                   "Call Wall estimate\n" +
                   DoubleToString(callWall, _Digits) + "\nResistance +" +
                   DoubleToString(distance, 1) + "%",
                   CallWallColor, ANCHOR_LEFT_LOWER);
      }
      else
         ObjectDelete(0, "AIGamma_CallLbl");

      if(ShowPutSupport && putSupport != EMPTY_VALUE)
      {
         const double distance = ((cls - putSupport) / MathAbs(cls)) * 100.0;
         DrawLabel("AIGamma_PutLbl", barTime, putSupport,
                   "Put Wall estimate\n" +
                   DoubleToString(putSupport, _Digits) + "\nSupport -" +
                   DoubleToString(distance, 1) + "%",
                   PutSupportColor, ANCHOR_LEFT_UPPER);
      }
      else
         ObjectDelete(0, "AIGamma_PutLbl");
   }

   if(g_hasAISignal && ShowAISignal)
   {
      const string direction = g_aiBuy ? "BUY (heuristic)" : "SELL (heuristic)";
      const string label =
         direction + "\nConfidence: " + DoubleToString(g_aiConf, 0) + "%\n" +
         "Entry: " + DoubleToString(g_aiEntry, _Digits) + "\n" +
         "Stop: " + DoubleToString(g_aiStop, _Digits) + "\n" +
         "Target: " + DoubleToString(g_aiTarget, _Digits);
      const double yPos = g_aiBuy ? low[last] * 0.992 : high[last] * 1.008;
      DrawLabel("AIGamma_AILbl", barTime, yPos, label,
                g_aiBuy ? clrLime : clrRed,
                g_aiBuy ? ANCHOR_UPPER : ANCHOR_LOWER);
   }
   else
      ObjectDelete(0, "AIGamma_AILbl");

   DrawInfoTable(gammaFlip, callWall, putSupport, cls);
   ChartRedraw();
}

//+------------------------------------------------------------------+
void DrawLabel(const string name,
               const datetime barTime,
               const double price,
               const string text,
               const color textColor,
               const ENUM_ANCHOR_POINT anchor)
{
   if(ObjectFind(0, name) < 0)
      ObjectCreate(0, name, OBJ_TEXT, 0, barTime, price);

   ObjectSetString(0, name, OBJPROP_TEXT, text);
   ObjectMove(0, name, 0, barTime, price);
   ObjectSetInteger(0, name, OBJPROP_COLOR, textColor);
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE, 9);
   ObjectSetString(0, name, OBJPROP_FONT, "Consolas");
   ObjectSetInteger(0, name, OBJPROP_ANCHOR, anchor);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
}

//+------------------------------------------------------------------+
void DrawInfoTable(const double gammaFlip,
                   const double callWall,
                   const double putSupport,
                   const double cls)
{
   string regime = "Unavailable";
   if(gammaFlip != EMPTY_VALUE)
      regime = (cls > gammaFlip) ? "Above VWAP proxy" : "Below VWAP proxy";

   string zoneWidth = "Unavailable";
   if(cls != 0.0 && callWall != EMPTY_VALUE &&
      putSupport != EMPTY_VALUE)
   {
      zoneWidth = DoubleToString(
         ((callWall - putSupport) / MathAbs(cls)) * 100.0, 1) + "%";
   }

   string signalStatus = "Off";
   if(ShowAISignal)
      signalStatus = g_hasAISignal
         ? "Active (" + DoubleToString(g_aiConf, 0) + "%)"
         : "No setup";

   string panel =
      "GAMMA LEVELS - PRICE ACTION ESTIMATES\n" +
      "Gamma Flip / VWAP: " + DoubleToString(gammaFlip, _Digits) + "\n" +
      "Call Wall: " + DoubleToString(callWall, _Digits) + "\n" +
      "Put Wall: " + DoubleToString(putSupport, _Digits) + "\n" +
      "Regime: " + regime + "\n" +
      "Zone width: " + zoneWidth + "\n" +
      "Heuristic signal: " + signalStatus;

   const string name = "AIGamma_Table";
   if(ObjectFind(0, name) < 0)
   {
      ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_RIGHT_UPPER);
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE, 10);
      ObjectSetInteger(0, name, OBJPROP_YDISTANCE, 20);
      ObjectSetInteger(0, name, OBJPROP_ANCHOR, ANCHOR_RIGHT_UPPER);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
   }
   ObjectSetString(0, name, OBJPROP_TEXT, panel);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clrWhite);
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE, 9);
   ObjectSetString(0, name, OBJPROP_FONT, "Consolas");
}
//+------------------------------------------------------------------+
