import 'package:flutter/material.dart';
import '../models/budget_envelope.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/services/supabase_storage_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_inset_card.dart';
import '../../../core/widgets/app_section_header.dart';
import '../../../core/widgets/full_screen_image_viewer.dart';
import '../../auth_and_group/providers/auth_providers.dart';
import '../../auth_and_group/providers/trip_providers.dart';
import '../../auth_and_group/repository/auth_repository.dart';
import '../models/trip_expense.dart';
import '../providers/budget_providers.dart';
import 'add_expense_ocr_screen.dart';

class ExpenseDetailScreen extends ConsumerStatefulWidget {
  const ExpenseDetailScreen({super.key, this.expense});

  final TripExpense? expense;

  @override
  ConsumerState<ExpenseDetailScreen> createState() =>
      _ExpenseDetailScreenState();
}

class _ExpenseDetailScreenState extends ConsumerState<ExpenseDetailScreen> {
  late TripExpense? _currentExpense = widget.expense;
  bool _isDeleting = false;

  void _closeScreen() {
    if (GoRouter.maybeOf(context) != null) {
      context.pop();
    } else {
      Navigator.of(context).pop();
    }
  }

  Future<void> _editExpense(TripExpense current) async {
    final router = GoRouter.maybeOf(context);
    final updated = router != null
        ? await router.push<TripExpense>('/trip/budget/add', extra: current)
        : await Navigator.of(context).push<TripExpense>(
            MaterialPageRoute<TripExpense>(
              builder: (_) => AddExpenseOcrScreen(initialExpense: current),
            ),
          );
    if (updated != null && mounted) {
      setState(() => _currentExpense = updated);
    }
  }

  Future<void> _confirmDelete(String tripId, TripExpense current) async {
    if (_isDeleting) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Xóa khoản chi này?'),
        content: Text(
          'Khoản "${current.title}" (${AppFormatters.formatVnd(current.amount)}) '
          'sẽ bị xóa và hoàn lại vào hũ ${BudgetEnvelope.displayNameForCategory(current.category)}.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            key: const Key('expense_confirm_delete_button'),
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: const Text('Xóa'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isDeleting = true);
    try {
      await ref
          .read(budgetControllerProvider)
          .deleteExpense(tripId: tripId, expense: current);
      if (current.receiptStoragePath?.isNotEmpty == true) {
        try {
          await ref
              .read(supabaseStorageServiceProvider)
              .deleteFile(current.receiptStoragePath!);
        } catch (_) {}
      }
      HapticFeedback.lightImpact();
      if (!mounted) return;
      _closeScreen();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Không thể xóa khoản chi: $e')),
      );
    } finally {
      if (mounted) setState(() => _isDeleting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final currentExpense = _currentExpense;
    if (currentExpense == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Chi tiết khoản chi')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: AppEmptyState(
              icon: Icons.receipt_long_outlined,
              title: 'Không tìm thấy khoản chi',
              subtitle: 'Hãy chọn một khoản chi từ danh sách hoặc thêm hóa đơn mới.',
              actionLabel: 'Thêm khoản chi',
              onAction: () => context.push('/trip/budget/add'),
            ),
          ),
        ),
      );
    }

    final tripId = ref.watch(currentTripIdProvider) ?? 'demo-trip';
    final trip = ref.watch(currentTripProvider).asData?.value;
    final currentUser =
        ref.watch(authStateProvider).asData?.value ??
        ref.read(authRepositoryProvider).currentUser;
    final canManage =
        trip == null ||
        currentUser == null ||
        trip.hostId == currentUser.uid ||
        currentExpense.createdBy == currentUser.uid;
    final members =
        ref.watch(currentTripMembersProvider).asData?.value ?? const [];
    final memberNames = {
      for (final member in members) member.userId: member.displayName,
    };
    final splitEntries = currentExpense.splitDetails.entries.toList();
    final receiptUrl = currentExpense.receiptImageUrl;
    final spentAt = currentExpense.spentAt;

    return Scaffold(
      appBar: AppBar(
        leading: TextButton(
          onPressed: _closeScreen,
          child: const Text(
            'Đóng',
            style: TextStyle(color: AppColors.onPrimaryContainer),
          ),
        ),
        leadingWidth: 68,
        title: const Text('Chi tiết khoản chi'),
        actions: [
          if (canManage) ...[
            IconButton(
              key: const Key('expense_edit_button'),
              tooltip: 'Sửa khoản chi',
              icon: const Icon(Icons.edit_outlined),
              onPressed: _isDeleting ? null : () => _editExpense(currentExpense),
            ),
            IconButton(
              key: const Key('expense_delete_button'),
              tooltip: 'Xóa khoản chi',
              icon: const Icon(Icons.delete_outline, color: AppColors.error),
              onPressed: _isDeleting
                  ? null
                  : () => _confirmDelete(tripId, currentExpense),
            ),
          ],
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          AppInsetCard(
            borderRadius: 16,
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: receiptUrl == null
                      ? null
                      : () => FullScreenImageViewer.open(
                          context,
                          imageUrl: receiptUrl,
                          title: currentExpense.title,
                        ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: SizedBox(
                      height: 150,
                      width: double.infinity,
                      child: receiptUrl == null
                          ? const ColoredBox(
                              color: AppColors.surfaceContainerLow,
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    Icons.receipt_long,
                                    size: 42,
                                    color: AppColors.primary,
                                  ),
                                  SizedBox(height: 6),
                                  Text(
                                    'Chưa có ảnh hóa đơn',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: AppColors.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : Image.network(
                              receiptUrl,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => const Center(
                                child: Icon(
                                  Icons.broken_image_outlined,
                                  size: 42,
                                  color: AppColors.onSurfaceVariant,
                                ),
                              ),
                            ),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  currentExpense.title,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${AppFormatters.formatDate(spentAt)} • ${BudgetEnvelope.displayNameForCategory(currentExpense.category)}',
                  style: const TextStyle(
                    fontSize: 13,
                    color: AppColors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  AppFormatters.formatVnd(currentExpense.amount),
                  style: AppTheme.monoAmount(
                    fontSize: 28,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (currentExpense.isOcrScanned)
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: Chip(
                      avatar: Icon(Icons.document_scanner_outlined, size: 16),
                      label: Text('Đã quét OCR'),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          const AppSectionHeader(title: 'Hạch toán'),
          AppInsetCard(
            child: Column(
              children: [
                ListTile(
                  title: const Text('Người trả'),
                  trailing: Text(
                    currentExpense.paidByName,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                const Divider(indent: 16),
                ListTile(
                  title: const Text('Nguồn tiền'),
                  trailing: Text(
                    currentExpense.paymentSource == 'group_fund'
                        ? 'Quỹ chung'
                        : 'Chi hộ / ứng trước',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                const Divider(indent: 16),
                ListTile(
                  title: const Text('Hũ ngân sách'),
                  trailing: Text(
                    BudgetEnvelope.displayNameForCategory(currentExpense.category),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          AppSectionHeader(title: 'Phần chia (${splitEntries.length} người)'),
          AppInsetCard(
            child: Column(
              children: [
                for (var index = 0; index < splitEntries.length; index++)
                  Column(
                    children: [
                      ListTile(
                        title: Text(
                          memberNames[splitEntries[index].key] ??
                              splitEntries[index].key,
                        ),
                        trailing: Text(
                          AppFormatters.formatVnd(splitEntries[index].value),
                          style: AppTheme.monoAmount(),
                        ),
                      ),
                      if (index < splitEntries.length - 1)
                        const Divider(indent: 16),
                    ],
                  ),
              ],
            ),
          ),
          if (currentExpense.note?.isNotEmpty == true) ...[
            const SizedBox(height: 20),
            const AppSectionHeader(title: 'Ghi chú'),
            AppInsetCard(
              padding: const EdgeInsets.all(16),
              child: Text(currentExpense.note!),
            ),
          ],
        ],
      ),
    );
  }
}
