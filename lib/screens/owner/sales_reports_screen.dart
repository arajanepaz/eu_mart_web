// -----------------------------------------------------------------------------
// Module overview: Builds owner sales reports and aggregates transaction data into totals and business indicators.
// Comments in this file document non-obvious behavior and maintenance intent.
// -----------------------------------------------------------------------------

import 'package:cloud_firestore/cloud_firestore.dart';
import 'dart:convert';
import 'dart:html' as html;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

// Screen widget for builds owner sales reports and aggregates transaction data into totals and business indicators.
class SalesReportsScreen extends StatefulWidget {
  // Handles the sales reports screen logic used by this module.
  const SalesReportsScreen({super.key});

  @override
  State<SalesReportsScreen> createState() => _SalesReportsScreenState();
}

// Owns the mutable UI state and business interactions for the corresponding screen widget.
class _SalesReportsScreenState extends State<SalesReportsScreen> {
  String _selectedFilter = 'This Month';
  DateTime _specificDate = DateTime.now();
  DateTimeRange _dateRange = DateTimeRange(
    start: DateTime.now().subtract(const Duration(days: 6)),
    end: DateTime.now(),
  );
  DateTime _selectedMonth = DateTime(DateTime.now().year, DateTime.now().month);

  // Display-only grouping; raw numeric values are kept in CSV exports.
  static final NumberFormat _currencyNumber = NumberFormat('#,##0.00', 'en_US');
  static final NumberFormat _wholeNumber = NumberFormat('#,##0', 'en_US');
  String _formatMoney(num value) => _currencyNumber.format(value);
  String _formatCount(num value) => _wholeNumber.format(value);

  late Stream<QuerySnapshot<Map<String, dynamic>>> _transactionsStream;

  @override
  void initState() {
    super.initState();
    _transactionsStream = _makeTransactionsStream();
  }

  // All date bounds are local calendar midnights. The upper bound is
  // exclusive, so late-night sales on the chosen end date remain included.
  ({DateTime? start, DateTime? end}) _reportingBounds() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    switch (_selectedFilter) {
      case 'Today':
        return (
          start: today,
          end: DateTime(today.year, today.month, today.day + 1),
        );
      case 'This Week':
        final start = today.subtract(Duration(days: today.weekday - 1));
        return (start: start, end: start.add(const Duration(days: 7)));
      case 'This Month':
        return (
          start: DateTime(now.year, now.month),
          end: DateTime(now.year, now.month + 1),
        );
      case 'Monthly':
        return (
          start: DateTime(_selectedMonth.year, _selectedMonth.month),
          end: DateTime(_selectedMonth.year, _selectedMonth.month + 1),
        );
      case 'Specific Date':
        return (
          start: DateTime(
            _specificDate.year,
            _specificDate.month,
            _specificDate.day,
          ),
          end: DateTime(
            _specificDate.year,
            _specificDate.month,
            _specificDate.day + 1,
          ),
        );
      case 'Date Range':
        return (
          start: DateTime(
            _dateRange.start.year,
            _dateRange.start.month,
            _dateRange.start.day,
          ),
          end: DateTime(
            _dateRange.end.year,
            _dateRange.end.month,
            _dateRange.end.day + 1,
          ),
        );
      default:
        return (start: null, end: null);
    }
  }

  // Query only the selected period, to avoid reading the entire history for
  // date-bound reports. The explicit All filter retrieves full history.
  Stream<QuerySnapshot<Map<String, dynamic>>> _makeTransactionsStream() {
    final bounds = _reportingBounds();
    Query<Map<String, dynamic>> query = FirebaseFirestore.instance.collection(
      'transactions',
    );
    if (bounds.start != null) {
      query = query.where(
        'createdAt',
        isGreaterThanOrEqualTo: Timestamp.fromDate(bounds.start!),
      );
    }
    if (bounds.end != null) {
      query = query.where(
        'createdAt',
        isLessThan: Timestamp.fromDate(bounds.end!),
      );
    }
    return query.snapshots();
  }

  double _money(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '') ?? 0;
  }

  // Only completed/paid sales count as revenue. Older sales may omit status.
  bool _isCompletedSale(Map<String, dynamic> transaction) {
    final status = (transaction['status'] ?? 'completed')
        .toString()
        .trim()
        .toLowerCase();
    return status == 'completed' || status == 'paid' || status == 'success';
  }

  // Normalizes supported Firestore/date values into a Dart DateTime for consistent comparisons.
  DateTime? _readDate(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  // Use the same local calendar bounds for all summaries, charts and exports.
  bool _matchesFilter(DateTime? date) {
    if (date == null) return false;
    final bounds = _reportingBounds();
    if (bounds.start != null && date.isBefore(bounds.start!)) return false;
    if (bounds.end != null && !date.isBefore(bounds.end!)) return false;
    return true;
  }

  void _applyFilter(String name) {
    setState(() {
      _selectedFilter = name;
      _transactionsStream = _makeTransactionsStream();
    });
  }

  Future<void> _chooseSpecificDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _specificDate,
      firstDate: DateTime(2000),
      lastDate: DateTime(DateTime.now().year + 2, 12, 31),
      helpText: 'Select sales report date',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _specificDate = picked;
      _selectedFilter = 'Specific Date';
      _transactionsStream = _makeTransactionsStream();
    });
  }

  Future<void> _chooseDateRange() async {
    final picked = await showDateRangePicker(
      context: context,
      initialDateRange: _dateRange,
      firstDate: DateTime(2000),
      lastDate: DateTime(DateTime.now().year + 2, 12, 31),
      helpText: 'Select start and end dates',
      saveText: 'APPLY',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _dateRange = picked;
      _selectedFilter = 'Date Range';
      _transactionsStream = _makeTransactionsStream();
    });
  }

  Future<void> _chooseMonth() async {
    var year = _selectedMonth.year;
    var month = _selectedMonth.month;
    final picked = await showDialog<DateTime>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Select reporting month'),
          content: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButton<int>(
                value: month,
                items: [
                  for (var m = 1; m <= 12; m++)
                    DropdownMenuItem(
                      value: m,
                      child: Text(DateFormat('MMMM').format(DateTime(2024, m))),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) setDialogState(() => month = value);
                },
              ),
              const SizedBox(width: 14),
              DropdownButton<int>(
                value: year,
                items: [
                  for (var y = 2000; y <= DateTime.now().year + 2; y++)
                    DropdownMenuItem(value: y, child: Text('$y')),
                ],
                onChanged: (value) {
                  if (value != null) setDialogState(() => year = value);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.pop(dialogContext, DateTime(year, month)),
              child: const Text('Apply'),
            ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _selectedMonth = picked;
      _selectedFilter = 'Monthly';
      _transactionsStream = _makeTransactionsStream();
    });
  }

  String get _periodLabel {
    switch (_selectedFilter) {
      case 'Specific Date':
        return DateFormat('MMMM d, yyyy').format(_specificDate);
      case 'Date Range':
        return '${DateFormat('MMM d, yyyy').format(_dateRange.start)} – '
            '${DateFormat('MMM d, yyyy').format(_dateRange.end)}';
      case 'Monthly':
        return DateFormat('MMMM yyyy').format(_selectedMonth);
      case 'All':
        return 'All records';
      default:
        return _selectedFilter;
    }
  }

  Widget _filterChip(String label) {
    final selected = _selectedFilter == label;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) {
        switch (label) {
          case 'Specific Date':
            _chooseSpecificDate();
            break;
          case 'Date Range':
            _chooseDateRange();
            break;
          case 'Monthly':
            _chooseMonth();
            break;
          default:
            _applyFilter(label);
        }
      },
      selectedColor: const Color(0xFF1565C0),
      labelStyle: TextStyle(
        color: selected ? Colors.white : Colors.black87,
        fontWeight: FontWeight.w600,
      ),
    );
  }

  // Handles the summary card logic used by this module.
  Widget _summaryCard({
    required String title,
    required String value,
    required IconData icon,
    required Color color,
  }) {
    return TweenAnimationBuilder<double>(
      duration: const Duration(milliseconds: 520),
      tween: Tween(begin: 0.92, end: 1),
      curve: Curves.easeOutBack,
      builder: (context, scale, child) {
        return Transform.scale(scale: scale, child: child);
      },
      child: _SalesHoverCard(
        child: Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Colors.white, color.withValues(alpha: 0.055)],
            ),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: color.withValues(alpha: 0.13)),
          ),
          child: Row(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [color, color.withValues(alpha: 0.72)],
                  ),
                  borderRadius: BorderRadius.circular(15),
                  boxShadow: [
                    BoxShadow(
                      color: color.withValues(alpha: 0.22),
                      blurRadius: 12,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: Icon(icon, color: Colors.white, size: 26),
              ),
              // Handles the sized box logic used by this module.
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: Color(0xFF7A8494),
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    // Handles the sized box logic used by this module.
                    const SizedBox(height: 5),
                    Text(
                      value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFF172033),
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Handles the file timestamp logic used by this module.
  String _fileTimestamp() {
    final now = DateTime.now();

    return '${now.year}'
        '${now.month.toString().padLeft(2, '0')}'
        '${now.day.toString().padLeft(2, '0')}_'
        '${now.hour.toString().padLeft(2, '0')}'
        '${now.minute.toString().padLeft(2, '0')}';
  }

  // Handles the csv escape logic used by this module.
  String _csvEscape(dynamic value) {
    final text = value?.toString() ?? '';
    return '"${text.replaceAll('"', '""')}"';
  }

  // Handles the download csv logic used by this module.
  void _downloadCsv({
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> transactions,
  }) {
    final rows = <String>[
      [
        _csvEscape('Receipt Number'),
        _csvEscape('Date'),
        _csvEscape('Cashier'),
        _csvEscape('Total'),
        _csvEscape('Cash'),
        _csvEscape('Change'),
        _csvEscape('Net Cash Received'),
        _csvEscape('Status'),
      ].join(','),
    ];

    for (final document in transactions) {
      final data = document.data();
      final date = _readDate(data['createdAt']);

      rows.add(
        [
          _csvEscape(
            data['receiptNumber'] ?? data['transactionNumber'] ?? document.id,
          ),
          _csvEscape(date?.toIso8601String() ?? ''),
          _csvEscape(
            data['processedByName'] ??
                data['processedByEmail'] ??
                'Unknown Cashier',
          ),
          _csvEscape(_money(data['total']).toStringAsFixed(2)),
          _csvEscape(_money(data['cash']).toStringAsFixed(2)),
          _csvEscape(_money(data['change']).toStringAsFixed(2)),
          _csvEscape(
            (_money(data['cash']) - _money(data['change'])).toStringAsFixed(2),
          ),
          _csvEscape(data['status'] ?? 'completed'),
        ].join(','),
      );
    }

    final bytes = utf8.encode(rows.join('\n'));
    final blob = html.Blob([bytes], 'text/csv;charset=utf-8');
    final url = html.Url.createObjectUrlFromBlob(blob);

    final anchor = html.AnchorElement(href: url)
      ..setAttribute(
        'download',
        'eumart_sales_${_selectedFilter.toLowerCase().replaceAll(' ', '_')}_${_fileTimestamp()}.csv',
      )
      ..style.display = 'none';

    html.document.body?.children.add(anchor);
    anchor.click();
    anchor.remove();
    html.Url.revokeObjectUrl(url);

    ScaffoldMessenger.of(context).showSnackBar(
      // Handles the snack bar logic used by this module.
      const SnackBar(
        content: Text('Sales CSV downloaded successfully.'),
        backgroundColor: Colors.blue,
      ),
    );
  }

  // Handles the print sales report logic used by this module.
  Future<void> _printSalesReport({
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> transactions,
    required double totalSales,
    required int totalItemsSold,
    required double averageTransaction,
    required List<_ProductSales> topProducts,
  }) async {
    final settingsSnapshot = await FirebaseFirestore.instance
        .collection('settings')
        .doc('system')
        .get();

    final settings = settingsSnapshot.data() ?? <String, dynamic>{};

    final storeName = (settings['storeName'] ?? 'EÜ MART').toString();
    final storeAddress = (settings['storeAddress'] ?? '').toString();

    final document = pw.Document();

    document.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(32),
        build: (context) {
          return [
            pw.Text(
              storeName,
              style: pw.TextStyle(fontSize: 22, fontWeight: pw.FontWeight.bold),
            ),
            if (storeAddress.isNotEmpty)
              pw.Padding(
                padding: const pw.EdgeInsets.only(top: 4),
                child: pw.Text(storeAddress),
              ),
            pw.SizedBox(height: 8),
            pw.Text(
              'Sales Report — $_periodLabel',
              style: pw.TextStyle(fontSize: 17, fontWeight: pw.FontWeight.bold),
            ),
            pw.SizedBox(height: 16),
            pw.Table(
              border: pw.TableBorder.all(color: PdfColors.grey400),
              children: [
                pw.TableRow(
                  children: [
                    _pdfSummaryCell(
                      'Total Sales',
                      'PHP ${_formatMoney(totalSales)}',
                    ),
                    _pdfSummaryCell(
                      'Transactions',
                      _formatCount(transactions.length),
                    ),
                  ],
                ),
                pw.TableRow(
                  children: [
                    _pdfSummaryCell('Items Sold', _formatCount(totalItemsSold)),
                    _pdfSummaryCell(
                      'Average Transaction',
                      'PHP ${_formatMoney(averageTransaction)}',
                    ),
                  ],
                ),
              ],
            ),
            pw.SizedBox(height: 22),
            pw.Text(
              'Top-Selling Products',
              style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold),
            ),
            pw.SizedBox(height: 8),
            pw.TableHelper.fromTextArray(
              headers: const ['Rank', 'Product', 'Quantity', 'Sales'],
              data: topProducts.take(10).toList().asMap().entries.map((entry) {
                final product = entry.value;

                return [
                  '${entry.key + 1}',
                  product.productName,
                  _formatCount(product.quantity),
                  'PHP ${_formatMoney(product.sales)}',
                ];
              }).toList(),
              headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
              cellStyle: const pw.TextStyle(fontSize: 9),
            ),
            pw.SizedBox(height: 22),
            pw.Text(
              'Transactions',
              style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold),
            ),
            pw.SizedBox(height: 8),
            pw.TableHelper.fromTextArray(
              headers: const ['Receipt', 'Date', 'Cashier', 'Total'],
              data: transactions.map((document) {
                final data = document.data();
                final date = _readDate(data['createdAt']);

                return [
                  (data['receiptNumber'] ??
                          data['transactionNumber'] ??
                          document.id)
                      .toString(),
                  date == null
                      ? ''
                      : '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}',
                  (data['processedByName'] ??
                          data['processedByEmail'] ??
                          'Unknown Cashier')
                      .toString(),
                  'PHP ${_formatMoney(_money(data['total']))}',
                ];
              }).toList(),
              headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
              cellStyle: const pw.TextStyle(fontSize: 8),
            ),
          ];
        },
      ),
    );

    await Printing.layoutPdf(
      name: 'EUMART_Sales_${_selectedFilter.replaceAll(' ', '_')}.pdf',
      onLayout: (_) async => document.save(),
    );
  }

  // Handles the pdf summary cell logic used by this module.
  pw.Widget _pdfSummaryCell(String label, String value) {
    return pw.Padding(
      padding: const pw.EdgeInsets.all(10),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            label,
            style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700),
          ),
          pw.SizedBox(height: 3),
          pw.Text(
            value,
            style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _transactionsStream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          // Handles the center logic used by this module.
          return const Center(child: CircularProgressIndicator());
        }

        if (snapshot.hasError) {
          // Handles the center logic used by this module.
          return Center(
            child: Text(
              'Unable to load sales reports.\n${snapshot.error}',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.blue),
            ),
          );
        }

        final documents =
            List<QueryDocumentSnapshot<Map<String, dynamic>>>.from(
              snapshot.data?.docs ??
                  <QueryDocumentSnapshot<Map<String, dynamic>>>[],
            );

        final filtered = documents.where((document) {
          final data = document.data();
          if (!_isCompletedSale(data)) return false;

          // Checks whether the current value satisfies the matches filter rule used by this module.
          return _matchesFilter(_readDate(data['createdAt']));
        }).toList();

        double totalSales = 0;
        double totalCash = 0;
        int totalItemsSold = 0;

        final Map<String, _ProductSales> productSales = {};
        final Map<String, double> dailySales = {};

        for (final document in filtered) {
          final data = document.data();

          final saleTotal = _money(data['total']);
          totalSales += saleTotal;
          // Cash tendered includes change and is NOT the amount retained.
          // For cash-only POS sales, retained cash equals the net sale total.
          final tendered = _money(data['cash']);
          final change = _money(data['change']);
          final retained = tendered - change;
          totalCash += retained >= 0 ? retained : 0;

          final date = _readDate(data['createdAt']);

          if (date != null) {
            final key =
                '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
            dailySales[key] = (dailySales[key] ?? 0) + _money(data['total']);
          }

          final items = data['items'] as List<dynamic>? ?? <dynamic>[];

          for (final rawItem in items) {
            if (rawItem is! Map) continue;

            final item = Map<String, dynamic>.from(rawItem);
            final productName = (item['productName'] ?? 'Unknown Product')
                .toString();
            final quantity =
                (item['quantity'] as num?)?.toInt() ??
                int.tryParse(item['quantity']?.toString() ?? '') ??
                0;
            final subtotal = _money(item['subtotal']);
            if (quantity <= 0) continue;
            final productId = (item['productId'] ?? '').toString().trim();
            final productKey = productId.isEmpty
                ? 'name:${productName.toLowerCase()}'
                : 'id:$productId';

            totalItemsSold += quantity;

            final existing = productSales[productKey];

            if (existing == null) {
              productSales[productKey] = _ProductSales(
                productName: productName,
                quantity: quantity,
                sales: subtotal,
              );
            } else {
              existing.quantity += quantity;
              existing.sales += subtotal;
            }
          }
        }

        final topProducts = productSales.values.toList()
          ..sort((a, b) => b.quantity.compareTo(a.quantity));

        final double averageTransaction = filtered.isEmpty
            ? 0.0
            : totalSales / filtered.length;

        final sortedDailySales = dailySales.entries.toList()
          ..sort((a, b) => a.key.compareTo(b.key));

        double maxDailySales = 0;
        for (final entry in sortedDailySales) {
          if (entry.value > maxDailySales) {
            maxDailySales = entry.value;
          }
        }

        // Handles the container logic used by this module.
        return Container(
          color: const Color(0xFFF2F6FC),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0xFF0D47A1), Color(0xFF1976D2)],
                    ),
                    borderRadius: BorderRadius.circular(22),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x291565C0),
                        blurRadius: 22,
                        offset: Offset(0, 10),
                      ),
                    ],
                  ),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final compact = constraints.maxWidth < 900;

                      final title = Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Handles the row logic used by this module.
                          const Row(
                            children: [
                              Icon(
                                Icons.analytics_outlined,
                                color: Colors.white,
                                size: 27,
                              ),
                              SizedBox(width: 10),
                              Text(
                                'Sales Reports',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 24,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ],
                          ),
                          // Handles the sized box logic used by this module.
                          const SizedBox(height: 7),
                          Text(
                            'Review sales performance, '
                            'transactions, and top-selling products.',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.82),
                              fontSize: 13,
                            ),
                          ),
                        ],
                      );

                      final actions = Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          OutlinedButton.icon(
                            onPressed: filtered.isEmpty
                                ? null
                                : () => _downloadCsv(transactions: filtered),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              disabledForegroundColor: Colors.white54,
                              side: BorderSide(
                                color: Colors.white.withValues(alpha: 0.65),
                              ),
                              minimumSize: const Size(145, 46),
                            ),
                            icon: const Icon(Icons.table_view_outlined),
                            label: const Text('EXPORT CSV'),
                          ),
                          ElevatedButton.icon(
                            onPressed: filtered.isEmpty
                                ? null
                                : () => _printSalesReport(
                                    transactions: filtered,
                                    totalSales: totalSales,
                                    totalItemsSold: totalItemsSold,
                                    averageTransaction: averageTransaction,
                                    topProducts: topProducts,
                                  ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.white,
                              foregroundColor: const Color(0xFF1565C0),
                              disabledBackgroundColor: Colors.white54,
                              minimumSize: const Size(175, 46),
                              elevation: 0,
                            ),
                            icon: const Icon(Icons.print_outlined),
                            label: const Text(
                              'PRINT / SAVE PDF',
                              style: TextStyle(fontWeight: FontWeight.w800),
                            ),
                          ),
                        ],
                      );

                      if (compact) {
                        // Handles the column logic used by this module.
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            title,
                            // Handles the sized box logic used by this module.
                            const SizedBox(height: 18),
                            actions,
                          ],
                        );
                      }

                      // Handles the row logic used by this module.
                      return Row(
                        children: [
                          Expanded(child: title),
                          actions,
                        ],
                      );
                    },
                  ),
                ),
                // Handles the sized box logic used by this module.
                const SizedBox(height: 16),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(17),
                    border: Border.all(color: const Color(0xFFE1E9F3)),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x0F16395C),
                        blurRadius: 12,
                        offset: Offset(0, 5),
                      ),
                    ],
                  ),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _filterChip('Today'),
                      _filterChip('This Week'),
                      _filterChip('This Month'),
                      _filterChip('Monthly'),
                      _filterChip('Specific Date'),
                      _filterChip('Date Range'),
                      _filterChip('All'),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  child: Text(
                    'Showing sales for: $_periodLabel',
                    style: const TextStyle(
                      color: Color(0xFF53657C),
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                LayoutBuilder(
                  builder: (context, constraints) {
                    int count = 4;
                    if (constraints.maxWidth < 1100) {
                      count = 2;
                    }
                    if (constraints.maxWidth < 620) {
                      count = 1;
                    }

                    return GridView.count(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      crossAxisCount: count,
                      crossAxisSpacing: 14,
                      mainAxisSpacing: 14,
                      childAspectRatio: count == 4 ? 2.2 : 2.8,
                      children: [
                        _summaryCard(
                          title: 'Total Sales',
                          value: '₱${_formatMoney(totalSales)}',
                          icon: Icons.payments_rounded,
                          color: const Color(0xFF1565C0),
                        ),
                        _summaryCard(
                          title: 'Transactions',
                          value: _formatCount(filtered.length),
                          icon: Icons.receipt_long_outlined,
                          color: const Color(0xFF1565C0),
                        ),
                        _summaryCard(
                          title: 'Items Sold',
                          value: _formatCount(totalItemsSold),
                          icon: Icons.shopping_bag_outlined,
                          color: const Color(0xFF1976D2),
                        ),
                        _summaryCard(
                          title: 'Average Transaction',
                          value: '₱${_formatMoney(averageTransaction)}',
                          icon: Icons.trending_up_rounded,
                          color: const Color(0xFF1565C0),
                        ),
                      ],
                    );
                  },
                ),
                // Handles the sized box logic used by this module.
                const SizedBox(height: 18),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final isWide = constraints.maxWidth >= 950;

                    final chartCard = _SalesSectionCard(
                      title: 'Sales by Date',
                      subtitle:
                          'Daily sales performance for the selected period',
                      icon: Icons.bar_chart_rounded,
                      child: sortedDailySales.isEmpty
                          ? const SizedBox(
                              height: 250,
                              child: Center(
                                child: Text(
                                  'No sales data for this period.',
                                  style: TextStyle(color: Colors.grey),
                                ),
                              ),
                            )
                          : SizedBox(
                              height: 280,
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: sortedDailySales.map((entry) {
                                    final ratio = maxDailySales == 0
                                        ? 0.0
                                        : entry.value / maxDailySales;

                                    // Handles the container logic used by this module.
                                    return Container(
                                      width: 82,
                                      margin: const EdgeInsets.only(right: 14),
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.end,
                                        children: [
                                          Text(
                                            '₱${_formatCount(entry.value)}',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
                                          // Handles the sized box logic used by this module.
                                          const SizedBox(height: 6),
                                          TweenAnimationBuilder<double>(
                                            duration: const Duration(
                                              milliseconds: 650,
                                            ),
                                            curve: Curves.easeOutCubic,
                                            tween: Tween(begin: 0, end: ratio),
                                            builder: (context, value, child) {
                                              // Handles the container logic used by this module.
                                              return Container(
                                                height: 180 * value,
                                                width: 42,
                                                decoration: BoxDecoration(
                                                  gradient:
                                                      // Handles the linear gradient logic used by this module.
                                                      const LinearGradient(
                                                        begin:
                                                            Alignment.topCenter,
                                                        end: Alignment
                                                            .bottomCenter,
                                                        colors: [
                                                          Color(0xFF42A5F5),
                                                          Color(0xFF1565C0),
                                                        ],
                                                      ),
                                                  borderRadius:
                                                      BorderRadius.circular(9),
                                                  boxShadow: const [
                                                    BoxShadow(
                                                      color: Color(0x2A1565C0),
                                                      blurRadius: 10,
                                                      offset: Offset(0, 5),
                                                    ),
                                                  ],
                                                ),
                                              );
                                            },
                                          ),
                                          // Handles the sized box logic used by this module.
                                          const SizedBox(height: 8),
                                          Text(
                                            entry.key.substring(5),
                                            style: const TextStyle(
                                              fontSize: 11,
                                              color: Colors.grey,
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  }).toList(),
                                ),
                              ),
                            ),
                    );

                    final topProductsCard = _SalesSectionCard(
                      title: 'Top-Selling Products',
                      subtitle: 'Products with the highest quantity sold',
                      icon: Icons.emoji_events_outlined,
                      child: topProducts.isEmpty
                          ? const SizedBox(
                              height: 250,
                              child: Center(
                                child: Text(
                                  'No product sales for this period.',
                                  style: TextStyle(color: Colors.grey),
                                ),
                              ),
                            )
                          : Column(
                              children: topProducts.take(10).toList().asMap().entries.map((
                                entry,
                              ) {
                                final rank = entry.key + 1;
                                final product = entry.value;

                                // Handles the container logic used by this module.
                                return Container(
                                  margin: const EdgeInsets.only(bottom: 9),
                                  padding: const EdgeInsets.all(11),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFF8FBFF),
                                    borderRadius: BorderRadius.circular(13),
                                    border: Border.all(
                                      color: const Color(0xFFE6EDF6),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      CircleAvatar(
                                        radius: 18,
                                        backgroundColor: rank == 1
                                            ? const Color(0xFFC5DEFA)
                                            : const Color(0xFFE3F2FD),
                                        child: Text(
                                          '$rank',
                                          style: const TextStyle(
                                            color: Color(0xFF1565C0),
                                            fontWeight: FontWeight.w900,
                                          ),
                                        ),
                                      ),
                                      // Handles the sized box logic used by this module.
                                      const SizedBox(width: 11),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              product.productName,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontWeight: FontWeight.w800,
                                              ),
                                            ),
                                            Text(
                                              '${_formatCount(product.quantity)} item(s) sold',
                                              style: const TextStyle(
                                                color: Colors.grey,
                                                fontSize: 11,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      Text(
                                        '₱${_formatMoney(product.sales)}',
                                        style: const TextStyle(
                                          color: Color(0xFF1565C0),
                                          fontWeight: FontWeight.w900,
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              }).toList(),
                            ),
                    );

                    if (isWide) {
                      // Handles the row logic used by this module.
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(flex: 3, child: chartCard),
                          // Handles the sized box logic used by this module.
                          const SizedBox(width: 18),
                          Expanded(flex: 2, child: topProductsCard),
                        ],
                      );
                    }

                    // Handles the column logic used by this module.
                    return Column(
                      children: [
                        chartCard,
                        // Handles the sized box logic used by this module.
                        const SizedBox(height: 18),
                        topProductsCard,
                      ],
                    );
                  },
                ),
                // Handles the sized box logic used by this module.
                const SizedBox(height: 18),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 15,
                  ),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFFEAF3FF), Color(0xFFF6FAFF)],
                    ),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: const Color(0xFFD7E7FA)),
                  ),
                  child: Row(
                    children: [
                      // Handles the icon logic used by this module.
                      const Icon(
                        Icons.account_balance_wallet_outlined,
                        color: Color(0xFF1565C0),
                      ),
                      // Handles the sized box logic used by this module.
                      const SizedBox(width: 10),
                      // Handles the expanded logic used by this module.
                      const Expanded(
                        child: Text(
                          'NET CASH RECEIVED (AFTER CHANGE)',
                          style: TextStyle(
                            color: Color(0xFF53657C),
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      Text(
                        '₱${_formatMoney(totalCash)}',
                        style: const TextStyle(
                          color: Color(0xFF1565C0),
                          fontSize: 18,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// Private UI/data helper used only inside this module.
class _SalesHoverCard extends StatefulWidget {
  final Widget child;

  // Handles the sales hover card logic used by this module.
  const _SalesHoverCard({required this.child});

  @override
  State<_SalesHoverCard> createState() => _SalesHoverCardState();
}

// Owns the mutable UI state and business interactions for the corresponding screen widget.
class _SalesHoverCardState extends State<_SalesHoverCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    // Handles the mouse region logic used by this module.
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        transform: Matrix4.translationValues(0, _hovered ? -5 : 0, 0),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
              color: _hovered
                  ? const Color(0x2416385A)
                  : const Color(0x1116385A),
              blurRadius: _hovered ? 22 : 12,
              offset: Offset(0, _hovered ? 10 : 5),
            ),
          ],
        ),
        child: widget.child,
      ),
    );
  }
}

// Private UI/data helper used only inside this module.
class _SalesSectionCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final Widget child;

  // Handles the sales section card logic used by this module.
  const _SalesSectionCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    // Handles the container logic used by this module.
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Colors.white, Color(0xFFFBFDFF)],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE1E9F3)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x1216385A),
            blurRadius: 16,
            offset: Offset(0, 7),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: const Color(0xFFEAF3FF),
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(icon, color: const Color(0xFF1565C0), size: 22),
              ),
              // Handles the sized box logic used by this module.
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: Color(0xFF172033),
                        fontSize: 19,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        color: Color(0xFF8A95A4),
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          // Handles the sized box logic used by this module.
          const SizedBox(height: 18),
          child,
        ],
      ),
    );
  }
}

// Private UI/data helper used only inside this module.
class _ProductSales {
  final String productName;
  int quantity;
  double sales;

  _ProductSales({
    required this.productName,
    required this.quantity,
    required this.sales,
  });
}
