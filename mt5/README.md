# GRANCEL AI MULTI-TIMEFRAME BOT V1.2

MetaTrader 5 Expert Advisor (MQL5).

## Analysis and POI execution
- H4 + H1: EMA 50/200 directional agreement.
- M15: EMA 20/50 directional agreement.
- M15 POIs: Order Block, unmitigated FVG, and IFVG.
- Requires at least 2 of 3 zone types to cluster into a common POI.
- Requires recent M5 directional displacement.
- When a valid POI forms, the EA places a pending limit order at the POI midpoint and waits for price to retrace.
- BUY LIMIT is only placed below Ask; SELL LIMIT only above Bid.
- Pending orders expire after 8 hours by default.
- One open position or pending order per symbol and magic number.
- The EA does not chase price with a market order if price has already passed the POI.

## Execution defaults
- Live execution enabled by input.
- Fixed lot 0.01.
- Stop loss: 1.5 x M5 ATR(14) from the pending entry.
- Take profit: 2R.
- Break-even after 1R once the position is filled.
- Maximum 3 pending entries per day per chart instance.
- Daily equity-loss lock: 2%.
- Spread filter: 120 points.

## Installation
1. Download `Grancel_AI_MTF_V1.mq5`.
2. In MT5 desktop, open File > Open Data Folder.
3. Open MQL5 > Experts and copy the file there.
4. Open MetaEditor and compile the file.
5. Attach the EA to the chart/symbol you want, enable Algo Trading, and allow live trading in EA settings.
6. Run one chart per symbol. It uses broker market data delivered to MT5.

## Important
- This is a rules-based EA, not a proven profitable AI model.
- It has not yet been compiled in MetaEditor, backtested, or verified on a live broker account.
- The 85/100 and 100/100 scores are rule-confluence scores, not measured win probabilities.
- Fixed 0.01 lot may be too large for a small balance depending on symbol, contract size, leverage, and stop distance. Confirm risk in Strategy Tester/demo before live use.
- Do not share MT5 passwords or investor credentials.
- The EA executes only while MT5 desktop/VPS is running.
