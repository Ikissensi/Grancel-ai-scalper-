# GRANCEL AI MULTI-TIMEFRAME BOT V1.1

MetaTrader 5 Expert Advisor (MQL5).

## Analysis flow
- H4 + H1: EMA 50/200 directional agreement.
- M15: EMA 20/50 directional agreement.
- M15 zones: Order Block, unmitigated Fair Value Gap (FVG), and Inverse Fair Value Gap (IFVG).
- M5: completed-candle liquidity sweep and displacement confirmation.
- A trade is permitted only when at least 2 of 3 zone types (OB/FVG/IFVG) align with the HTF/MTF direction and price is near those zones.
- Zone confluence score: 2 zones = 85/100; 3 zones = 100/100. This is a rules score, not a statistical probability or win-rate estimate.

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
4. Open MetaEditor and compile the file.
5. Attach the EA to the chart/symbol you want, enable Algo Trading, and allow live trading in EA settings.
6. Run one chart per symbol. It uses broker market data delivered to MT5; no external feed key is required.

## Important
- This is a rules-based EA, not a proven profitable AI model.
- It has not yet been compiled in MetaEditor, backtested, or verified on a live broker account.
- Fixed 0.01 lot may be too large for a small balance depending on symbol, contract size, leverage, and stop distance. Confirm risk in Strategy Tester/demo before live use.
- Do not share MT5 passwords or investor credentials.
- The EA executes only while MT5 desktop/VPS is running.
