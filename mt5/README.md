# GRANCEL AI MULTI-TIMEFRAME BOT V1.0

MetaTrader 5 Expert Advisor (MQL5).

## Analysis flow
- H4 + H1: EMA 50/200 directional agreement.
- M15: EMA 20/50 directional agreement.
- M5: previous 8-bar liquidity sweep, close back through the range, and displacement confirmation.
- Entry is considered only after a completed M5 candle.

## Execution defaults
- Live execution enabled by input.
- Fixed lot 0.01.
- Stop loss: 1.5 x M5 ATR(14).
- Take profit: 2R.
- Break-even after 1R.
- Maximum 3 entries per day per chart instance.
- Daily equity-loss lock: 2%.
- One open position per symbol and magic number.
- Spread filter: 120 points.

## Installation
1. Download `Grancel_AI_MTF_V1.mq5`.
2. In MT5 desktop, open File > Open Data Folder.
3. Open MQL5 > Experts and copy the file there.
4. Open MetaEditor, compile the file, and attach the EA to the chart/symbol you want.
5. Turn on Algo Trading and allow live trading in the EA settings.
6. Run one chart per symbol. The EA uses broker market data delivered to MT5; no external price-feed key is required.

## Important
- This is an initial rules-based EA, not a proven profitable AI model.
- It has not yet been compiled in MetaEditor, backtested, or verified on a live broker account.
- Fixed 0.01 lot may be too large for a small balance depending on symbol, contract size, leverage, and stop distance. Confirm the risk in MT5 Strategy Tester/demo before live use.
- Do not share your MT5 password or investor credentials.
- The EA does not connect to a website or cloud service. It executes only while MT5 desktop/VPS is running.
