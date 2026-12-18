# Gamma Levels for MetaTrader 5

`AIGammaLevels.mq5` is an educational MetaTrader 5 indicator that plots price-action estimates for a gamma flip, call wall, and put wall.

## Important limitation

This indicator does **not** calculate options gamma exposure (GEX), use an options chain, or identify institutional options positioning. The “Gamma Flip” is a daily-reset, tick-volume-weighted VWAP proxy. The call and put walls are rolling price extremes adjusted by ATR, then smoothed with an EMA. Its optional buy/sell labels are rule-based heuristics, not an AI model or financial advice.

True options-derived gamma levels require options-chain data such as strike, expiry, open interest, implied volatility, and contract-level Greeks. Those data are not supplied by this indicator.

## Install

1. Copy `AIGammaLevels.mq5` into the MetaTrader 5 `MQL5/Indicators` folder.
2. Open the file in MetaEditor and compile it.
3. In MetaTrader 5, refresh Navigator and attach **Gamma Levels (price-action estimates)** to a chart.

The indicator uses the chart symbol and timeframe. Tick volume and the broker's server-day boundary affect the VWAP estimate.
