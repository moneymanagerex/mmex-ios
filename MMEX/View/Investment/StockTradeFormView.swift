//
//  StockTradeFormView.swift
//  MMEX
//
//  Form for executing buy/sell stock trades.
//

import SwiftUI

struct StockTradeFormView: View {
    @EnvironmentObject var vm: ViewModel
    @Environment(\.dismiss) var dismiss
    
    let stock: StockData?
    
    @State private var stockId: DataId
    @State private var cashAccountId: DataId = .void
    @State private var quantity: String = ""
    @State private var pricePerShare: String = ""
    @State private var commission: String = ""
    @State private var tradeDate = Date()
    @State private var notes: String = ""
    @State private var isBuy = true
    @State private var showError = false
    @State private var errorMessage = ""
    @State private var isSaved = false
    
    init(stock: StockData? = nil) {
        self.stock = stock
        _stockId = State(initialValue: stock?.id ?? DataId())
    }
    
    private var availableStocks: [StockData] {
        Array(vm.stockList.data.readyValue?.values ?? [:].values)
    }
    
    private var cashAccounts: [AccountData] {
        vm.accountList.data.readyValue?.values.filter {
            $0.type == .checking || $0.type == .cash
        } ?? []
    }
    
    private var investmentAccounts: [AccountData] {
        vm.accountList.data.readyValue?.values.filter {
            $0.type == .investment || $0.type == .shares
        } ?? []
    }
    
    private var selectedStock: StockData? {
        availableStocks.first { $0.id == stockId }
    }
    
    private var parsedQuantity: Double {
        Double(quantity.replacingOccurrences(of: ",", with: "")) ?? 0
    }
    
    private var parsedPrice: Double {
        Double(pricePerShare.replacingOccurrences(of: ",", with: "")) ?? 0
    }
    
    private var parsedCommission: Double {
        Double(commission.replacingOccurrences(of: ",", with: "")) ?? 0
    }
    
    private var totalAmount: Double {
        let qty = abs(parsedQuantity)
        let gross = qty * parsedPrice
        if isBuy {
            return gross + parsedCommission
        } else {
            return gross - parsedCommission
        }
    }
    
    private var isValid: Bool {
        !stockId.isVoid &&
        !cashAccountId.isVoid &&
        parsedQuantity > 0 &&
        parsedPrice > 0 &&
        parsedCommission >= 0
    }
    
    var body: some View {
        Form {
            // Trade Type
            Section(header: Text("Trade Type")) {
                Picker("Action", selection: $isBuy) {
                    Text("Buy").tag(true)
                    Text("Sell").tag(false)
                }
                .pickerStyle(.segmented)
                .listRowBackground(isBuy ? Color.red.opacity(0.05) : Color.green.opacity(0.05))
            }
            
            // Stock Selection
            Section(header: Text("Stock")) {
                if stock != nil {
                    // Pre-selected stock (from detail view)
                    HStack {
                        Text("Stock:")
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(stock?.name ?? "")
                            .fontWeight(.medium)
                        if let sym = stock?.symbol, !sym.isEmpty {
                            Text("(\(sym))")
                                .foregroundColor(.secondary)
                        }
                    }
                } else {
                    Picker("Stock", selection: $stockId) {
                        Text("Select a stock").tag(DataId())
                        ForEach(availableStocks, id: \.id) { s in
                            Text("\(s.name) \(s.symbol.isEmpty ? "" : "(\(s.symbol))")").tag(s.id)
                        }
                    }
                }
            }
            
            // Trade Details
            Section(header: Text("Trade Details")) {
                TextField("Quantity", text: $quantity)
                    .keyboardType(.decimalPad)
                
                TextField("Price per Share", text: $pricePerShare)
                    .keyboardType(.decimalPad)
                
                TextField("Commission / Fees", text: $commission)
                    .keyboardType(.decimalPad)
                
                DatePicker("Trade Date", selection: $tradeDate, displayedComponents: .date)
            }
            
            // Cash Account
            Section(header: Text("Cash Account")) {
                Picker("Account", selection: $cashAccountId) {
                    Text("Select account").tag(DataId())
                    ForEach(cashAccounts, id: \.id) { account in
                        Text("\(account.name) (\(account.type.rawValue))").tag(account.id)
                    }
                }
                
                if let stock = selectedStock {
                    let accountName = vm.accountList.data.readyValue?[stock.accountId]?.name ?? ""
                    if !accountName.isEmpty {
                        HStack {
                            Text("Investment Account:")
                                .foregroundColor(.secondary)
                            Spacer()
                            Text(accountName)
                        }
                    }
                }
            }
            
            // Summary
            Section(header: Text("Summary")) {
                HStack {
                    Text("Total Cash \(isBuy ? "Outflow" : "Inflow"):")
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(formatMoney(totalAmount))
                        .font(.headline)
                        .foregroundColor(isBuy ? .red : .green)
                }
                
                HStack {
                    Text("Net Amount:")
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(formatMoney(abs(parsedQuantity) * parsedPrice))
                }
                
                HStack {
                    Text("Commission:")
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(formatMoney(parsedCommission))
                }
            }
            
            // Notes
            Section(header: Text("Notes")) {
                TextField("Notes (optional)", text: $notes, axis: .vertical)
                    .lineLimit(3)
            }
            
            // Submit
            Section {
                Button(action: executeTrade) {
                    HStack {
                        Spacer()
                        Text(isBuy ? "Execute Buy" : "Execute Sell")
                            .fontWeight(.bold)
                        Spacer()
                    }
                }
                .disabled(!isValid)
                .listRowBackground(isBuy ? Color.red.opacity(0.1) : Color.green.opacity(0.1))
            }
        }
        .navigationTitle(stock != nil ? "\(isBuy ? "Buy" : "Sell") \(stock!.name)" : "Stock Trade")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // Pre-fill from stock data if available
            if let stock {
                pricePerShare = String(format: "%.2f", stock.purchasePrice)
                if cashAccountId.isVoid {
                    cashAccountId = stock.accountId
                }
            }
        }
        .alert("Error", isPresented: $showError) {
            Button("OK") { }
        } message: {
            Text(errorMessage)
        }
        .onChange(of: isSaved) { _, saved in
            if saved { dismiss() }
        }
    }
    
    private func executeTrade() {
        guard let db = vm.db else {
            errorMessage = "Database not connected"
            showError = true
            return
        }
        
        let signedQuantity = isBuy ? parsedQuantity : -parsedQuantity
        
        let input = StockTradeInput(
            stockId: stockId,
            accountId: selectedStock?.accountId ?? cashAccountId,
            cashAccountId: cashAccountId,
            quantity: signedQuantity,
            pricePerShare: parsedPrice,
            commission: parsedCommission,
            date: DateString(tradeDate),
            notes: notes
        )
        
        let result = InvestmentOperations.executeTrade(input: input, db: db)
        
        if result != nil {
            vm.notifyDataReloaded()
            isSaved = true
        } else {
            errorMessage = "Failed to execute trade. Please check your inputs and try again."
            showError = true
        }
    }
    
    private func formatMoney(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return "$" + (formatter.string(from: NSNumber(value: value)) ?? "0.00")
    }
}

#Preview {
    NavigationStack {
        StockTradeFormView()
            .environmentObject(ViewModel.withSampleData)
    }
}
