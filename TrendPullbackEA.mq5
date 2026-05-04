//+------------------------------------------------------------------+
//|                                       TrendPullbackEA.mq5        |
//|         EA baseado em alinhamento de EMAs + pullback + breakout  |
//|                              Versão 1.00                         |
//+------------------------------------------------------------------+
//
//  ESTRATÉGIA:
//  1. Alinhamento de alta : EMA25 > EMA50 > EMA100  →  busca COMPRA
//     Alinhamento de baixa: EMA25 < EMA50 < EMA100  →  busca VENDA
//
//  2. Pullback: price recua até tocar a EMA25 ou EMA50
//
//  3. Entrada: fechamento do candle que rompe a EMA25 após o pullback
//     Stop Loss : mínima (BUY) / máxima (SELL) do candle de breakout
//     Take Profit: entry +/- risco × RR
//
//+------------------------------------------------------------------+

#property copyright   "TrendPullback EA"
#property version     "1.00"
#property description "Entrada em pullback com alinhamento EMA 25/50/100"

#include <Trade\Trade.mqh>
#include <Trade\PositionInfo.mqh>

//============================================================
//  PARÂMETROS DE ENTRADA
//============================================================

input group "━━━ CONFIGURAÇÃO GERAL ━━━"
input ENUM_TIMEFRAMES InpTimeframe  = PERIOD_H1;    // Timeframe de Análise
input ulong           InpMagic      = 202401;       // Magic Number
input string          InpComment    = "EMA_PB";     // Comentário da Ordem

input group "━━━ MÉDIAS MÓVEIS EXPONENCIAIS ━━━"
input int             InpEMA_Fast   = 25;           // EMA Rápida  (períodos)
input int             InpEMA_Mid    = 50;           // EMA Média   (períodos)
input int             InpEMA_Slow   = 100;          // EMA Lenta   (períodos)

input group "━━━ GESTÃO DE RISCO ━━━"
input double          InpLot        = 0.01;         // Volume em Lotes
input double          InpRR         = 1.5;          // Ratio Risco:Retorno (TP = RR × risco)
input int             InpMaxPos     = 1;            // Máximo de Posições Simultâneas

input group "━━━ PARÂMETROS DO SETUP ━━━"
input int             InpLookback   = 20;           // Janela de Busca do Pullback (candles)
input double          InpTouchPips  = 3.0;          // Tolerância de Toque nas EMAs (pips)

//============================================================
//  VARIÁVEIS GLOBAIS
//============================================================

CTrade        g_trade;
CPositionInfo g_pos;

int      g_hFast    = INVALID_HANDLE;
int      g_hMid     = INVALID_HANDLE;
int      g_hSlow    = INVALID_HANDLE;

datetime g_lastBar  = 0;
double   g_pipSize  = 0.0;

//============================================================
//  OnInit
//============================================================
int OnInit()
{
   if(InpEMA_Fast >= InpEMA_Mid || InpEMA_Mid >= InpEMA_Slow)
   {
      Alert("ERRO: Períodos das EMAs devem ser crescentes (ex: 25 < 50 < 100)!");
      return INIT_FAILED;
   }
   if(InpLot <= 0 || InpRR <= 0 || InpLookback < 2)
   {
      Alert("ERRO: Parâmetros inválidos (Lot, RR ou Lookback)!");
      return INIT_FAILED;
   }

   g_trade.SetExpertMagicNumber(InpMagic);
   g_trade.SetDeviationInPoints(10);
   g_trade.SetTypeFilling(GetFillingMode());

   g_hFast = iMA(_Symbol, InpTimeframe, InpEMA_Fast, 0, MODE_EMA, PRICE_CLOSE);
   g_hMid  = iMA(_Symbol, InpTimeframe, InpEMA_Mid,  0, MODE_EMA, PRICE_CLOSE);
   g_hSlow = iMA(_Symbol, InpTimeframe, InpEMA_Slow, 0, MODE_EMA, PRICE_CLOSE);

   if(g_hFast == INVALID_HANDLE || g_hMid == INVALID_HANDLE || g_hSlow == INVALID_HANDLE)
   {
      Alert("ERRO: Falha ao criar indicadores EMA!");
      return INIT_FAILED;
   }

   // Detecta tamanho do pip (funciona para FX 4/5 dígitos, índices e metais)
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   g_pipSize  = (digits == 3 || digits == 5)
                ? SymbolInfoDouble(_Symbol, SYMBOL_POINT) * 10.0
                : SymbolInfoDouble(_Symbol, SYMBOL_POINT);

   Print("═══════════════════════════════════════════════════");
   Print("  TrendPullback EA  |  Versão 1.00  |  Iniciado");
   Print("  Símbolo   : ", _Symbol);
   Print("  Timeframe : ", EnumToString(InpTimeframe));
   Print("  EMAs      : ", InpEMA_Fast, " / ", InpEMA_Mid, " / ", InpEMA_Slow);
   Print("  Lote      : ", DoubleToString(InpLot, 2),
         "  |  R:R = 1:", DoubleToString(InpRR, 1));
   Print("  Lookback  : ", InpLookback, " candles",
         "  |  Touch buffer: ", DoubleToString(InpTouchPips, 1), " pips");
   Print("═══════════════════════════════════════════════════");

   return INIT_SUCCEEDED;
}

//============================================================
//  OnDeinit
//============================================================
void OnDeinit(const int reason)
{
   if(g_hFast != INVALID_HANDLE) IndicatorRelease(g_hFast);
   if(g_hMid  != INVALID_HANDLE) IndicatorRelease(g_hMid);
   if(g_hSlow != INVALID_HANDLE) IndicatorRelease(g_hSlow);
}

//============================================================
//  OnTick  —  processamento apenas no fechamento de candle
//============================================================
void OnTick()
{
   datetime barTime = iTime(_Symbol, InpTimeframe, 0);
   if(barTime == g_lastBar) return;
   g_lastBar = barTime;

   if(CountPositions() >= InpMaxPos) return;

   int needed = InpLookback + 4;

   double emaFast[], emaMid[], emaSlow[];
   MqlRates r[];

   ArraySetAsSeries(emaFast, true);
   ArraySetAsSeries(emaMid,  true);
   ArraySetAsSeries(emaSlow, true);
   ArraySetAsSeries(r,       true);

   if(CopyBuffer(g_hFast, 0, 0, needed, emaFast) < needed) return;
   if(CopyBuffer(g_hMid,  0, 0, needed, emaMid)  < needed) return;
   if(CopyBuffer(g_hSlow, 0, 0, needed, emaSlow) < needed) return;
   if(CopyRates(_Symbol, InpTimeframe, 0, needed, r) < needed) return;

   double buf = InpTouchPips * g_pipSize;

   // Alinhamento avaliado no candle [1] (último fechado)
   bool isBullish = (emaFast[1] > emaMid[1] && emaMid[1] > emaSlow[1]);
   bool isBearish = (emaFast[1] < emaMid[1] && emaMid[1] < emaSlow[1]);

   if(isBullish) TryBuy(r, emaFast, emaMid, buf);
   if(isBearish) TrySell(r, emaFast, emaMid, buf);
}

//============================================================
//  SETUP DE COMPRA
//============================================================
//
//  Condições (todas simultâneas):
//  A) Alinhamento bullish: EMA25 > EMA50 > EMA100 [checado antes da chamada]
//  B) Candle [1] fechou ACIMA da EMA25           → breakout confirmado
//  C) O candle de breakout "veio de baixo":
//     - seu low tocou a EMA25, OU o candle [2] fechou abaixo da EMA25
//  D) Ao menos um candle na janela de lookback
//     teve o low tocando a EMA25 ou EMA50        → pullback detectado
//
void TryBuy(const MqlRates &r[], const double &fast[], const double &mid[], double buf)
{
   // B) Breakout: fechamento acima da EMA25
   if(r[1].close <= fast[1]) return;

   // C) Confirmação de que o movimento veio de baixo da EMA25
   bool cameFromBelow = (r[1].low <= fast[1] + buf) || (r[2].close < fast[2]);
   if(!cameFromBelow) return;

   // D) Pullback: algum candle tocou EMA25 ou EMA50 na janela de busca
   bool pullbackFound = false;
   for(int i = 1; i <= InpLookback && i < ArraySize(r); i++)
   {
      if(r[i].low <= fast[i] + buf || r[i].low <= mid[i] + buf)
      {
         pullbackFound = true;
         break;
      }
   }
   if(!pullbackFound) return;

   double entry = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double sl    = NormalizeDouble(r[1].low, _Digits);
   double risk  = entry - sl;

   if(!ValidateRisk(risk)) return;

   double tp = NormalizeDouble(entry + risk * InpRR, _Digits);

   LogSetup("BUY", entry, sl, tp, risk);

   if(!g_trade.Buy(InpLot, _Symbol, entry, sl, tp, InpComment))
      Print("Erro ao abrir BUY [", g_trade.ResultRetcode(), "]: ",
            g_trade.ResultRetcodeDescription());
}

//============================================================
//  SETUP DE VENDA
//============================================================
//
//  Condições (todas simultâneas):
//  A) Alinhamento bearish: EMA25 < EMA50 < EMA100 [checado antes da chamada]
//  B) Candle [1] fechou ABAIXO da EMA25           → breakout confirmado
//  C) O candle de breakout "veio de cima":
//     - seu high tocou a EMA25, OU o candle [2] fechou acima da EMA25
//  D) Ao menos um candle na janela de lookback
//     teve o high tocando a EMA25 ou EMA50        → pullback detectado
//
void TrySell(const MqlRates &r[], const double &fast[], const double &mid[], double buf)
{
   // B) Breakout: fechamento abaixo da EMA25
   if(r[1].close >= fast[1]) return;

   // C) Confirmação de que o movimento veio de cima da EMA25
   bool cameFromAbove = (r[1].high >= fast[1] - buf) || (r[2].close > fast[2]);
   if(!cameFromAbove) return;

   // D) Pullback: algum candle tocou EMA25 ou EMA50 na janela de busca
   bool pullbackFound = false;
   for(int i = 1; i <= InpLookback && i < ArraySize(r); i++)
   {
      if(r[i].high >= fast[i] - buf || r[i].high >= mid[i] - buf)
      {
         pullbackFound = true;
         break;
      }
   }
   if(!pullbackFound) return;

   double entry = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double sl    = NormalizeDouble(r[1].high, _Digits);
   double risk  = sl - entry;

   if(!ValidateRisk(risk)) return;

   double tp = NormalizeDouble(entry - risk * InpRR, _Digits);

   LogSetup("SELL", entry, sl, tp, risk);

   if(!g_trade.Sell(InpLot, _Symbol, entry, sl, tp, InpComment))
      Print("Erro ao abrir SELL [", g_trade.ResultRetcode(), "]: ",
            g_trade.ResultRetcodeDescription());
}

//============================================================
//  FUNÇÕES AUXILIARES
//============================================================

// Valida se o risco (distância até o SL) é compatível com o broker
bool ValidateRisk(double risk)
{
   if(risk <= 0)
   {
      Print("Risco calculado inválido (", DoubleToString(risk, _Digits), ")");
      return false;
   }

   double minDist = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL)
                    * SymbolInfoDouble(_Symbol, SYMBOL_POINT);

   if(risk < minDist)
   {
      Print("SL muito próximo — risco: ", DoubleToString(risk, _Digits),
            "  |  mínimo do broker: ", DoubleToString(minDist, _Digits));
      return false;
   }
   return true;
}

// Conta posições abertas por este EA neste símbolo
int CountPositions()
{
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
      if(g_pos.SelectByIndex(i) &&
         g_pos.Symbol() == _Symbol &&
         g_pos.Magic()  == InpMagic)
         count++;
   return count;
}

// Detecta o modo de preenchimento suportado pelo símbolo
ENUM_ORDER_TYPE_FILLING GetFillingMode()
{
   uint filling = (uint)SymbolInfoInteger(_Symbol, SYMBOL_FILLING_MODE);
   if((filling & SYMBOL_FILLING_FOK) != 0) return ORDER_FILLING_FOK;
   if((filling & SYMBOL_FILLING_IOC) != 0) return ORDER_FILLING_IOC;
   return ORDER_FILLING_RETURN;
}

// Log formatado dos parâmetros de cada ordem
void LogSetup(string type, double entry, double sl, double tp, double risk)
{
   double riskPips = risk / g_pipSize;
   double tpPips   = riskPips * InpRR;

   Print("──────────────────────────────────────────");
   Print("  ▶ SINAL ", type);
   Print("  Entry : ", DoubleToString(entry, _Digits));
   Print("  SL    : ", DoubleToString(sl,    _Digits),
         "  (-", DoubleToString(riskPips, 1), " pips)");
   Print("  TP    : ", DoubleToString(tp,    _Digits),
         "  (+", DoubleToString(tpPips,   1), " pips)");
   Print("  R:R   : 1:", DoubleToString(InpRR, 1));
   Print("──────────────────────────────────────────");
}
//+------------------------------------------------------------------+
