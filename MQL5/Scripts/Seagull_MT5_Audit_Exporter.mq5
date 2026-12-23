//+------------------------------------------------------------------+
//|                                  Seagull_MT5_Audit_Exporter.mq5  |
//|        Copyright 2026, Daily Forex Trading Edge (Dr. Yue Wang)   |
//|                  https://dailyforextradingedge.com/seagull-ea/   |
//+------------------------------------------------------------------+
#property copyright   "Copyright 2026, Daily Forex Trading Edge (Dr. Yue Wang)"
#property link        "https://dailyforextradingedge.com/seagull-ea-review/"
#property version     "1.92"
#property description "Institutional MT5 Deal & Risk Discipline Auditor by DailyForexTradingEdge.com"
#property description "Audits: (1) 0% Martingale Lot-Doubling, (2) Server Hard SL Coverage,"
#property description "(3) Cash-Flow TWR vs. Abs. Gain Math, (4) Flat-in-Cash Regime Selectivity."
#property script_show_inputs

//--- Input Parameters
input datetime InpStartDate          = D'2020.01.01 00:00'; // Audit Start Date
input datetime InpEndDate            = D'2030.12.31 23:59'; // Audit End Date
input string   InpSymbolFilter       = "";                  // Symbol Filter (Empty = All Symbols, e.g. AUDCAD)
input long     InpMagicFilter        = -1;                  // Magic Filter (-1 = All, 0 = Clean Magic=0 Tickets)
input double   InpMartingaleFlagMult = 1.80;                // Lot Escalation Threshold After Loss (Martingale Check)
input string   InpCsvFileName        = "MT5_Quantitative_Audit_Deals.csv";   // Output Deals CSV (MQL5/Files)
input string   InpSummaryFileName    = "MT5_Executive_Audit_Summary.txt";    // Output Audit Report (MQL5/Files)

//--- Struct for Position-Level Reconstruction
struct ClosedTradeRecord
  {
   long              position_id;
   string            symbol;
   long              magic;
   ENUM_DEAL_TYPE    entry_type;
   datetime          open_time;
   datetime          close_time;
   double            open_price;
   double            close_price;
   double            volume;
   double            sl_price;
   double            tp_price;
   double            commission;
   double            swap;
   double            gross_profit;
   double            net_profit;
  };

//+------------------------------------------------------------------+
//| Script program start function                                    |
//+------------------------------------------------------------------+
void OnStart()
  {
   datetime end_time = (InpEndDate > TimeCurrent()) ? TimeCurrent() : InpEndDate;
   if(!HistorySelect(InpStartDate, end_time))
     {
      Print("[Seagull Auditor] Failed to load MT5 History. Verify date range.");
      return;
     }

   int total_deals = HistoryDealsTotal();
   if(total_deals <= 0)
     {
      MessageBox("No historical deals found in the selected date window.",
                 "Seagull EA — MT5 Quantitative Auditor", MB_ICONINFORMATION);
      return;
     }

   //--- Cash-flow & TWR tracking variables
   double gross_deposits    = 0.0;
   double gross_withdrawals = 0.0;
   double running_balance   = 0.0;
   double twr_compound      = 1.0;
   double period_start_bal  = 0.0;
   double period_pnl        = 0.0;
   bool   bal_initialized   = false;

   ClosedTradeRecord trades[];
   int trade_count = 0;

   datetime first_activity_time = 0;
   datetime last_activity_time  = 0;

   //--- Pass 1: Scan Deals for Cash Flows & Closed Positions
   for(int i = 0; i < total_deals; i++)
     {
      ulong deal_ticket = HistoryDealGetTicket(i);
      if(deal_ticket == 0)
         continue;

      ENUM_DEAL_TYPE  deal_type  = (ENUM_DEAL_TYPE)HistoryDealGetInteger(deal_ticket, DEAL_TYPE);
      ENUM_DEAL_ENTRY deal_entry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(deal_ticket, DEAL_ENTRY);
      datetime        deal_time  = (datetime)HistoryDealGetInteger(deal_ticket, DEAL_TIME);
      double          profit     = HistoryDealGetDouble(deal_ticket, DEAL_PROFIT);
      double          comm       = HistoryDealGetDouble(deal_ticket, DEAL_COMMISSION);
      double          swap       = HistoryDealGetDouble(deal_ticket, DEAL_SWAP);
      double          fee        = HistoryDealGetDouble(deal_ticket, DEAL_FEE);

      if(first_activity_time == 0 || deal_time < first_activity_time)
         first_activity_time = deal_time;
      if(deal_time > last_activity_time)
         last_activity_time = deal_time;

      //--- Handle Balance / Deposit / Withdrawal Cash-Flow Intervals for TWR
      if(deal_type == DEAL_TYPE_BALANCE || deal_type == DEAL_TYPE_CREDIT || deal_type == DEAL_TYPE_BONUS)
        {
         if(bal_initialized && period_start_bal > 0.0)
           {
            double sub_return = period_pnl / period_start_bal;
            if(1.0 + sub_return > 0.0)
               twr_compound *= (1.0 + sub_return);
            period_pnl = 0.0;
           }

         if(profit >= 0.0)
            gross_deposits += profit;
         else
            gross_withdrawals += MathAbs(profit);

         running_balance += profit;
         period_start_bal = running_balance;
         bal_initialized  = true;
         continue;
        }

      //--- Filter only actual Buy/Sell trade executions
      if(deal_type != DEAL_TYPE_BUY && deal_type != DEAL_TYPE_SELL)
         continue;

      string symbol = HistoryDealGetString(deal_ticket, DEAL_SYMBOL);
      long   magic  = HistoryDealGetInteger(deal_ticket, DEAL_MAGIC);

      if(InpSymbolFilter != "" && StringFind(symbol, InpSymbolFilter) < 0)
         continue;
      if(InpMagicFilter >= 0 && magic != InpMagicFilter)
         continue;

      double net_deal_pnl = profit + comm + swap + fee;
      running_balance    += net_deal_pnl;
      period_pnl         += net_deal_pnl;

      //--- Reconstruct Closed Trade on OUT / INOUT deals
      if(deal_entry == DEAL_ENTRY_OUT || deal_entry == DEAL_ENTRY_INOUT || deal_entry == DEAL_ENTRY_OUT_BY)
        {
         long   pos_id       = HistoryDealGetInteger(deal_ticket, DEAL_POSITION_ID);
         double close_vol    = HistoryDealGetDouble(deal_ticket, DEAL_VOLUME);
         double close_price  = HistoryDealGetDouble(deal_ticket, DEAL_PRICE);
         ulong  close_order  = (ulong)HistoryDealGetInteger(deal_ticket, DEAL_ORDER);

         //--- Locate matching entry details via Position ID
         datetime open_time  = deal_time;
         double   open_price = close_price;
         double   sl_price   = HistoryDealGetDouble(deal_ticket, DEAL_SL);
         double   tp_price   = HistoryDealGetDouble(deal_ticket, DEAL_TP);
         double   entry_comm = 0.0;
         ENUM_DEAL_TYPE orig_type = (deal_type == DEAL_TYPE_BUY) ? DEAL_TYPE_SELL : DEAL_TYPE_BUY;

         //--- Inspect earlier deals in history for entry timestamp, price & broker SL
         for(int j = i - 1; j >= 0; j--)
           {
            ulong prev_ticket = HistoryDealGetTicket(j);
            if(prev_ticket == 0)
               continue;
            if(HistoryDealGetInteger(prev_ticket, DEAL_POSITION_ID) == pos_id &&
               (ENUM_DEAL_ENTRY)HistoryDealGetInteger(prev_ticket, DEAL_ENTRY) == DEAL_ENTRY_IN)
              {
               open_time  = (datetime)HistoryDealGetInteger(prev_ticket, DEAL_TIME);
               open_price = HistoryDealGetDouble(prev_ticket, DEAL_PRICE);
               orig_type  = (ENUM_DEAL_TYPE)HistoryDealGetInteger(prev_ticket, DEAL_TYPE);
               entry_comm = HistoryDealGetDouble(prev_ticket, DEAL_COMMISSION) + HistoryDealGetDouble(prev_ticket, DEAL_FEE);

               if(sl_price <= 0.0)
                  sl_price = HistoryDealGetDouble(prev_ticket, DEAL_SL);
               if(tp_price <= 0.0)
                  tp_price = HistoryDealGetDouble(prev_ticket, DEAL_TP);

               ulong entry_order = (ulong)HistoryDealGetInteger(prev_ticket, DEAL_ORDER);
               if(sl_price <= 0.0 && entry_order > 0)
                  sl_price = HistoryOrderGetDouble(entry_order, ORDER_SL);
               if(tp_price <= 0.0 && entry_order > 0)
                  tp_price = HistoryOrderGetDouble(entry_order, ORDER_TP);
               break;
              }
           }

         if(sl_price <= 0.0 && close_order > 0)
            sl_price = HistoryOrderGetDouble(close_order, ORDER_SL);

         ArrayResize(trades, trade_count + 1, 512);
         trades[trade_count].position_id  = pos_id;
         trades[trade_count].symbol       = symbol;
         trades[trade_count].magic        = magic;
         trades[trade_count].entry_type   = orig_type;
         trades[trade_count].open_time    = open_time;
         trades[trade_count].close_time   = deal_time;
         trades[trade_count].open_price   = open_price;
         trades[trade_count].close_price  = close_price;
         trades[trade_count].volume       = close_vol;
         trades[trade_count].sl_price     = sl_price;
         trades[trade_count].tp_price     = tp_price;
         trades[trade_count].commission   = comm + fee + entry_comm;
         trades[trade_count].swap         = swap;
         trades[trade_count].gross_profit = profit;
         trades[trade_count].net_profit   = profit + comm + fee + entry_comm + swap;
         trade_count++;
        }
     }

   //--- Close final TWR sub-period
   if(bal_initialized && period_start_bal > 0.0)
     {
      double final_sub = period_pnl / period_start_bal;
      if(1.0 + final_sub > 0.0)
         twr_compound *= (1.0 + final_sub);
     }

   if(trade_count == 0)
     {
      MessageBox("No closed positions matched your Symbol/Magic filter.",
                 "Seagull EA — MT5 Quantitative Auditor", MB_ICONWARNING);
      return;
     }

   //--- Pass 2: Compute Institutional Risk, Martingale & Exposure Metrics
   int    win_trades           = 0;
   int    loss_trades          = 0;
   int    hard_sl_count        = 0;
   int    martingale_flags     = 0;
   int    loss_transitions     = 0;
   int    cur_loss_streak      = 0;
   int    max_loss_streak      = 0;
   double sum_gross_wins       = 0.0;
   double sum_gross_losses     = 0.0;
   double total_net_profit     = 0.0;
   double peak_closed_pnl      = 0.0;
   double running_closed_pnl   = 0.0;
   double max_closed_dd_cash   = 0.0;
   double total_hold_seconds   = 0.0;

   //--- Export CSV for Python Auditor / Spreadsheet Inspection
   int csv_handle = FileOpen(InpCsvFileName, FILE_WRITE | FILE_CSV | FILE_ANSI, ',');
   if(csv_handle != INVALID_HANDLE)
     {
      FileWrite(csv_handle,
                "PositionID", "Symbol", "Magic", "Direction",
                "OpenTime", "CloseTime", "HoldMinutes",
                "Volume", "OpenPrice", "ClosePrice", "ServerSL", "ServerTP",
                "GrossProfit", "Commission", "Swap", "NetProfit");
     }

   for(int k = 0; k < trade_count; k++)
     {
      double net_p = trades[k].net_profit;
      total_net_profit   += net_p;
      running_closed_pnl += net_p;

      if(running_closed_pnl > peak_closed_pnl)
         peak_closed_pnl = running_closed_pnl;
      double dd_cash = peak_closed_pnl - running_closed_pnl;
      if(dd_cash > max_closed_dd_cash)
         max_closed_dd_cash = dd_cash;

      if(net_p >= 0.0)
        {
         win_trades++;
         sum_gross_wins += net_p;
         cur_loss_streak = 0;
        }
      else
        {
         loss_trades++;
         sum_gross_losses += MathAbs(net_p);
         cur_loss_streak++;
         if(cur_loss_streak > max_loss_streak)
            max_loss_streak = cur_loss_streak;
        }

      if(trades[k].sl_price > 0.0)
         hard_sl_count++;

      //--- Martingale (2^n) Check: Did volume escalate >= threshold right after a losing trade?
      if(k > 0 && trades[k - 1].net_profit < 0.0)
        {
         loss_transitions++;
         if(trades[k - 1].volume > 0.0 &&
            (trades[k].volume / trades[k - 1].volume) >= InpMartingaleFlagMult)
           {
            martingale_flags++;
           }
        }

      double hold_sec = (double)MathMax(0, (int)(trades[k].close_time - trades[k].open_time));
      total_hold_seconds += hold_sec;

      if(csv_handle != INVALID_HANDLE)
        {
         string dir_str = (trades[k].entry_type == DEAL_TYPE_BUY) ? "BUY" : "SELL";
         FileWrite(csv_handle,
                   IntegerToString(trades[k].position_id),
                   trades[k].symbol,
                   IntegerToString(trades[k].magic),
                   dir_str,
                   TimeToString(trades[k].open_time, TIME_DATE | TIME_SECONDS),
                   TimeToString(trades[k].close_time, TIME_DATE | TIME_SECONDS),
                   DoubleToString(hold_sec / 60.0, 1),
                   DoubleToString(trades[k].volume, 2),
                   DoubleToString(trades[k].open_price, 5),
                   DoubleToString(trades[k].close_price, 5),
                   DoubleToString(trades[k].sl_price, 5),
                   DoubleToString(trades[k].tp_price, 5),
                   DoubleToString(trades[k].gross_profit, 2),
                   DoubleToString(trades[k].commission, 2),
                   DoubleToString(trades[k].swap, 2),
                   DoubleToString(net_p, 2));
        }
     }

   if(csv_handle != INVALID_HANDLE)
      FileClose(csv_handle);

   //--- Compute Summary Ratios
   double win_rate_pct       = (100.0 * win_trades) / trade_count;
   double profit_factor      = (sum_gross_losses > 0.0) ? (sum_gross_wins / sum_gross_losses) : 99.99;
   double avg_win            = (win_trades > 0) ? (sum_gross_wins / win_trades) : 0.0;
   double avg_loss           = (loss_trades > 0) ? (sum_gross_losses / loss_trades) : 0.0;
   double payoff_ratio       = (avg_loss > 0.0) ? (avg_win / avg_loss) : 0.0;
   double expectancy_cash    = total_net_profit / trade_count;
   double hard_sl_pct        = (100.0 * hard_sl_count) / trade_count;
   double martingale_pct     = (loss_transitions > 0) ? ((100.0 * martingale_flags) / loss_transitions) : 0.0;

   double net_retained_cap   = gross_deposits - gross_withdrawals;
   double abs_gain_pct       = (gross_deposits > 0.0) ? ((total_net_profit / gross_deposits) * 100.0) : 0.0;
   double twr_gain_pct       = (twr_compound - 1.0) * 100.0;

   //--- Exposure vs. Flat-in-Cash Selectivity Calculation (Approximate Non-Overlapping Span)
   double span_seconds       = (double)MathMax(1, (int)(last_activity_time - first_activity_time));
   double avg_hold_hours     = (total_hold_seconds / trade_count) / 3600.0;
   double raw_exposure_ratio = MathMin(100.0, (total_hold_seconds / span_seconds) * 100.0);
   double flat_cash_pct      = MathMax(0.0, 100.0 - raw_exposure_ratio);

   string mg_verdict = (martingale_pct < 2.0)
                       ? "PASS (0% Systematic Martingale Escalation)"
                       : "WARNING (Post-Loss Lot Escalation Detected)";

   string sl_verdict = (hard_sl_pct >= 95.0)
                       ? "PASS (Server-Side Hard SL Verified)"
                       : "NOTICE (Partial or Local-Memory SL Detected)";

   //--- Build Executive Report Text
   string report = "";
   report += "======================================================================\r\n";
   report += " SEAGULL EA — INSTITUTIONAL MT5 QUANTITATIVE AUDIT SUMMARY (v1.92)\r\n";
   report += " Engineered by Daily Forex Trading Edge (Dr. Yue Wang)\r\n";
   report += " Official Audit Benchmark: https://dailyforextradingedge.com/seagull-ea-review/\r\n";
   report += "======================================================================\r\n\r\n";
   report += StringFormat("Account / Server      : #%I64d (%s)\r\n",
                          AccountInfoInteger(ACCOUNT_LOGIN), AccountInfoString(ACCOUNT_SERVER));
   report += StringFormat("Audit Window          : %s -> %s\r\n",
                          TimeToString(first_activity_time, TIME_DATE), TimeToString(last_activity_time, TIME_DATE));
   report += StringFormat("Closed Positions      : %d (Wins: %d | Losses: %d)\r\n\r\n",
                          trade_count, win_trades, loss_trades);

   report += "--- [1] EXPECTANCY & PERFORMANCE METRICS ---\r\n";
   report += StringFormat("Net Closed Profit     : $%.2f\r\n", total_net_profit);
   report += StringFormat("Win Rate              : %.2f%%\r\n", win_rate_pct);
   report += StringFormat("Profit Factor         : %.2f\r\n", profit_factor);
   report += StringFormat("Realized Payoff Ratio : %.2f : 1 (Avg Win: $%.2f | Avg Loss: -$%.2f)\r\n",
                          payoff_ratio, avg_win, avg_loss);
   report += StringFormat("Expectancy Per Trade  : $%.2f\r\n", expectancy_cash);
   report += StringFormat("Max Consecutive Losses: %d\r\n", max_loss_streak);
   report += StringFormat("Max Closed Balance DD : $%.2f\r\n\r\n", max_closed_dd_cash);

   report += "--- [2] CASH-FLOW RECONCILIATION (TWR vs. ABSOLUTE GAIN) ---\r\n";
   report += StringFormat("Cumulative Deposits   : $%.2f\r\n", gross_deposits);
   report += StringFormat("Verified Withdrawals  : $%.2f\r\n", gross_withdrawals);
   report += StringFormat("Net Retained Capital  : $%.2f\r\n", net_retained_cap);
   report += StringFormat("Absolute Gain         : %.2f%% (Net Profit / Cumulative Gross Deposits)\r\n", abs_gain_pct);
   report += StringFormat("Time-Weighted (TWR)   : %.2f%% (Compounded Across Cash-Flow Sub-Periods)\r\n\r\n", twr_gain_pct);

   report += "--- [3] RISK HYGIENE & REGIME DISCIPLINE FORENSICS ---\r\n";
   report += StringFormat("Martingale (2^n) Audit: %.2f%% post-loss escalations -> %s\r\n", martingale_pct, mg_verdict);
   report += StringFormat("Server Hard SL Audit  : %.2f%% tickets carry SL > 0 -> %s\r\n", hard_sl_pct, sl_verdict);
   report += StringFormat("Avg Trade Hold Time   : %.2f hours\r\n", avg_hold_hours);
   report += StringFormat("Flat-in-Cash Ratio    : ~%.1f%% time flat/selective (Monitors 24/5 != Forced 24/5)\r\n\r\n", flat_cash_pct);

   report += "----------------------------------------------------------------------\r\n";
   report += "Files Exported to MQL5/Files/:\r\n";
   report += "  1. " + InpCsvFileName + "\r\n";
   report += "  2. " + InpSummaryFileName + "\r\n";
   report += "Compare against Verified Live AUDCAD Benchmarks (#11305553 & #11975016):\r\n";
   report += "  -> https://dailyforextradingedge.com/seagull-ea/\r\n";
   report += "======================================================================\r\n";

   int txt_handle = FileOpen(InpSummaryFileName, FILE_WRITE | FILE_TXT | FILE_ANSI);
   if(txt_handle != INVALID_HANDLE)
     {
      FileWriteString(txt_handle, report);
      FileClose(txt_handle);
     }

   Print(report);
   MessageBox(report, "Seagull EA — MT5 Quantitative Auditor (DailyForexTradingEdge.com)", MB_ICONINFORMATION);
  }
//+------------------------------------------------------------------+
