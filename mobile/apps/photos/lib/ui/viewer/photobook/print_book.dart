import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/src/rust/api/photobook_api.dart";
import "package:photos/ui/viewer/photobook/book_order.dart";
import "package:photos/ui/viewer/photobook/editor_controls.dart";
import "package:photos/ui/viewer/photobook/editor_sheet.dart";
import "package:photos/ui/viewer/photobook/page_image.dart";
import "package:photos/utils/share_util.dart" show shareButtonRect;

Future<bool> confirmStop(BuildContext context, BookOrder order) async {
  final s = context.strings;
  ModalRoute<Object?>? prompt;
  order.dismissLeavePrompt = () async {
    if (prompt == null) await WidgetsBinding.instance.endOfFrame;
    final route = prompt;
    if (route != null && route.isCurrent) route.navigator!.pop();
    await route?.completed;
  };
  final leave = await showBottomSheetComponent<bool>(
    context: context,
    builder: (ctx) {
      prompt = ModalRoute.of(ctx);
      return BottomSheetComponent(
        title: s.photobookLeaveTitle,
        closeTooltip: s.close,
        message: s.photobookLeavePrompt,
        actions: [
          ButtonComponent(
            label: s.photobookStay,
            onTap: () => Navigator.pop(ctx, false),
          ),
          ButtonComponent(
            label: s.photobookLeave,
            variant: ButtonComponentVariant.critical,
            onTap: () => Navigator.pop(ctx, true),
          ),
        ],
      );
    },
  );
  if (leave == true) order.cancel();
  await prompt?.completed;
  order.dismissLeavePrompt = null;
  return leave == true;
}

String? _jobLabel(BookOrder order, StringsLocalizations s) {
  if (!order.showJob) return null;
  return switch (order.stage) {
    PrintStage.preparing => s.photobookPageProgress(
      page: order.page,
      count: order.book.pages.length,
    ),
    PrintStage.uploading => s.photobookProgress(percent: order.percent),
    PrintStage.opening ||
    PrintStage.sharing => s.photobookProgress(percent: 100),
    PrintStage.pdfReady => s.photobookPdfReadyChip,
    PrintStage.paymentReady => s.photobookPaymentReady,
    PrintStage.failed => order.pdfFailed ? s.photobookPdfFailed : s.failed,
    PrintStage.review || PrintStage.opened => null,
  };
}

Future<PrintTarget?> showPrintBook(
  BuildContext context,
  BookOrder order,
) async {
  order.sheetOpen = true;
  try {
    return await showEditorSheet<PrintTarget>(
      context: context,
      builder: (_) => PrintBook(order),
    );
  } finally {
    order.closeSheet();
  }
}

class OrderBar extends StatelessWidget {
  const OrderBar(this.order, this.onTap, {this.rail = false, super.key});

  final BookOrder order;
  final VoidCallback? onTap;
  final bool rail;

  double get buttonWidth =>
      order.hasUnseenResult && order.stage == PrintStage.paymentReady
      ? 148
      : 112;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: order,
    builder: (context, _) {
      final colors = context.componentColors;
      final s = context.strings;
      final count = order.book.pages.length;
      final price = Column(
        crossAxisAlignment: rail
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            rail ? order.amount : s.photobookPrice(amount: order.amount),
            style: TextStyles.large.copyWith(color: colors.textBase),
          ),
          const SizedBox(height: 2),
          Text(
            rail
                ? s.photobookDeliveryDetails(count: count)
                : s.photobookPrintDetails(count: count),
            textAlign: rail ? TextAlign.center : TextAlign.start,
            style: TextStyles.mini.copyWith(color: colors.textLight),
          ),
        ],
      );
      final button = ButtonComponent(
        label: _jobLabel(order, s) ?? s.photobookOrder,
        onTap: onTap,
        isDisabled: onTap == null,
        shouldSurfaceExecutionStates: false,
      );
      if (rail) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            price,
            const SizedBox(height: Spacing.sm),
            button,
          ],
        );
      }
      return EditorBar(
        bottom: true,
        child: Row(
          children: [
            Expanded(child: price),
            const SizedBox(width: Spacing.sm),
            SizedBox(width: buttonWidth, child: button),
          ],
        ),
      );
    },
  );
}

class PrintBook extends StatelessWidget {
  const PrintBook(this.order, {super.key});
  final BookOrder order;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: order,
    builder: (context, _) {
      final s = context.strings;
      final review = order.stage == PrintStage.review;
      if (order.hasUnseenResult && ModalRoute.isCurrentOf(context) == true) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) order.markResultSeen();
        });
      }
      return EditorSheet(
        title: order.exporting
            ? s.photobookExportPdf
            : order.running && order.stage != PrintStage.sharing
            ? s.photobookPreparing
            : s.photobookOrderTitle,
        content: review ? _Review(order) : _Preparation(order),
        footer: MediaQuery.orientationOf(context) == Orientation.portrait
            ? null
            : review
            ? _Payment(order)
            : _PrintActions(order),
      );
    },
  );
}

class _Cover extends StatelessWidget {
  const _Cover(this.order, this.size);
  final BookOrder order;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: const BoxDecoration(
      color: Colors.white,
      boxShadow: Shadows.soft,
    ),
    child: PageImage(order.deck, 0),
  );
}

class _Spine extends StatelessWidget {
  const _Spine(this.title);
  final String title;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final style = TextStyles.mini.copyWith(
      color: context.componentColors.textLight,
    );
    final label = title.isEmpty
        ? s.photobookBlankSpine
        : s.photobookSpine(title: title);
    return LayoutBuilder(
      builder: (context, box) {
        final painter = TextPainter(
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        );
        bool fits(String line) {
          painter.text = TextSpan(text: line, style: style);
          painter.layout();
          return painter.width <= box.maxWidth;
        }

        var line = label;
        if (title.isNotEmpty && !fits(label)) {
          final chars = title.characters;
          int low = 0, high = chars.length;
          while (low < high) {
            final n = (low + high) ~/ 2;
            final candidate = s.photobookSpine(
              title: "${chars.take((n + 1) ~/ 2)}…${chars.takeLast(n ~/ 2)}",
            );
            if (fits(candidate)) {
              line = candidate;
              low = n + 1;
            } else {
              high = n;
            }
          }
        }
        painter.dispose();
        return Text(line, semanticsLabel: label, maxLines: 1, style: style);
      },
    );
  }
}

class _Review extends StatelessWidget {
  const _Review(this.order);
  final BookOrder order;

  Widget _message(
    BuildContext context,
    String label, {
    String? detail,
    bool retry = false,
  }) {
    final colors = context.componentColors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyles.bodyBold.copyWith(color: colors.textBase),
        ),
        if (detail != null) ...[
          const SizedBox(height: Spacing.xs),
          Text(
            detail,
            style: TextStyles.mini.copyWith(color: colors.textLight),
          ),
        ],
        if (retry)
          TextButton(
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              alignment: AlignmentDirectional.centerStart,
              minimumSize: const Size(64, 40),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: order.checkDelivery,
            child: Text(context.strings.retry),
          ),
      ],
    );
  }

  Widget _row(
    BuildContext context,
    Widget content, {
    PrintTarget? target,
    Widget? trailing,
  }) {
    final colors = context.componentColors;
    final fine = trailing == null
        ? target == null
        : order.delivery == Delivery.available;
    return InkWell(
      onTap: target == null ? null : () => Navigator.pop(context, target),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Spacing.lg,
          vertical: Spacing.md,
        ),
        child: Row(
          children: [
            if (order.delivery == Delivery.checking && trailing != null)
              const SizedBox.square(
                dimension: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: fine
                      ? colors.green.withValues(alpha: .13)
                      : colors.fillDark,
                ),
                child: Center(
                  child: HugeIcon(
                    icon: fine
                        ? HugeIcons.strokeRoundedTick02
                        : HugeIcons.strokeRoundedAlertCircle,
                    size: 15,
                    color: fine ? colors.green : colors.textLight,
                  ),
                ),
              ),
            const SizedBox(width: Spacing.md),
            Expanded(child: content),
            if (target != null)
              HugeIcon(
                icon: HugeIcons.strokeRoundedArrowRight01,
                size: 18,
                color: colors.textLight,
              ),
            if (trailing != null) ...[
              const SizedBox(width: Spacing.sm),
              trailing,
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _chooseCountry(BuildContext context) async {
    final s = context.strings;
    final countries = [
      for (final code in deliveryCountries)
        (code: code, name: s.photobookDeliveryCountry(code: code)),
    ]..sort((a, b) => a.name.compareTo(b.name));
    final selected = await showBottomSheetComponent<String>(
      context: context,
      builder: (ctx) => BottomSheetComponent(
        title: s.photobookSelectCountry,
        closeTooltip: s.close,
        content: Flexible(
          child: SizedBox(
            height: MediaQuery.sizeOf(ctx).height * .6,
            child: SingleChildScrollView(
              child: MenuGroupComponent(
                items: [
                  for (final country in countries)
                    MenuComponent(
                      title: country.name,
                      trailing: order.country == country.code
                          ? HugeIcon(
                              icon: HugeIcons.strokeRoundedTick02,
                              color: ctx.componentColors.green,
                            )
                          : null,
                      onTap: () => Navigator.pop(ctx, country.code),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (selected != null && context.mounted) order.chooseCountry(selected);
  }

  Widget _delivery(BuildContext context) {
    final colors = context.componentColors;
    final s = context.strings;
    final country = s.photobookDeliveryCountry(code: order.country ?? "");
    return _row(
      context,
      ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 80),
        child: IndexedStack(
          alignment: AlignmentDirectional.centerStart,
          index: order.delivery.index,
          children: [
            for (final state in Delivery.values)
              switch (state) {
                Delivery.choose => _message(context, s.photobookSelectCountry),
                Delivery.checking => _message(
                  context,
                  s.photobookDeliveryCheck,
                ),
                Delivery.available => _message(
                  context,
                  s.photobookDeliver(
                    code: order.country ?? "",
                    country: country,
                  ),
                  detail: s.photobookDeliveryTime,
                ),
                Delivery.unavailable => _message(
                  context,
                  s.photobookNoDelivery,
                ),
                Delivery.failed => _message(
                  context,
                  order.error == PrintError.invalidBook ||
                          order.error == PrintError.invalidTitle
                      ? _failure(order, s)
                      : s.photobookCheckFailed,
                  retry: true,
                ),
              },
          ],
        ),
      ),
      trailing: InkWell(
        borderRadius: BorderRadius.circular(Radii.md),
        onTap: () => _chooseCountry(context),
        child: Container(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * .34,
          ),
          padding: const EdgeInsets.all(Spacing.sm),
          decoration: BoxDecoration(
            color: colors.fillDark,
            borderRadius: BorderRadius.circular(Radii.md),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  country,
                  style: TextStyles.mini.copyWith(color: colors.textBase),
                ),
              ),
              const SizedBox(width: Spacing.xs),
              const HugeIcon(
                icon: HugeIcons.strokeRoundedArrowDown01,
                size: 16,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final colors = context.componentColors;
    final book = order.book;
    String paymentHint(Delivery state) => switch (state) {
      Delivery.choose => s.photobookChooseDelivery,
      Delivery.checking => s.photobookDeliveryCheck,
      Delivery.failed => s.photobookRetryDelivery,
      Delivery.unavailable => s.photobookNoDelivery,
      Delivery.available =>
        order.missing.isEmpty
            ? s.photobookOnlyBook
            : s.photobookMissingOriginal,
    };
    final rows = [
      if (order.empty.isNotEmpty)
        _row(
          context,
          _message(context, s.photobookEmptyPages(count: order.empty.length)),
          target: (page: order.empty.first, slot: null),
        ),
      if (order.soft.isNotEmpty)
        _row(
          context,
          _message(context, s.photobookSoftPhotos(count: order.soft.length)),
          target: order.soft.first,
        ),
      if (order.missing.isNotEmpty)
        _row(
          context,
          _message(
            context,
            s.photobookNoOriginals(count: order.missing.length),
          ),
          target: order.missing.first,
        ),
    ];
    if (rows.isEmpty) {
      rows.add(
        _row(
          context,
          _message(context, s.photobookReady, detail: s.photobookReadyDetails),
        ),
      );
    }
    rows.add(_delivery(context));
    Widget card(Widget child) => Material(
      color: colors.fillLight,
      borderRadius: Radii.buttonBorder,
      clipBehavior: Clip.antiAlias,
      child: child,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        card(
          Container(
            constraints: const BoxConstraints(minHeight: 64 + 2 * Spacing.md),
            padding: const EdgeInsets.symmetric(
              horizontal: Spacing.lg,
              vertical: 6,
            ),
            child: Row(
              children: [
                _Cover(order, 64),
                const SizedBox(width: Spacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        book.title.isEmpty ? s.photobookUntitled : book.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.bodyBold.copyWith(
                          color: colors.textBase,
                        ),
                      ),
                      const SizedBox(height: Spacing.xs),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          s.photobookSummary(count: book.pages.length),
                          style: TextStyles.mini.copyWith(
                            color: colors.textLight,
                          ),
                        ),
                      ),
                      _Spine(book.title),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: Spacing.md),
        card(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (i, row) in rows.indexed) ...[
                if (i > 0) Divider(height: 1, color: colors.strokeFaint),
                row,
              ],
            ],
          ),
        ),
        if (MediaQuery.orientationOf(context) == Orientation.portrait) ...[
          const SizedBox(height: Spacing.xl),
          _Payment(order),
        ],
        const SizedBox(height: Spacing.md),
        IndexedStack(
          alignment: Alignment.center,
          index: order.delivery.index,
          children: [
            for (final state in Delivery.values)
              Text(
                paymentHint(state),
                textAlign: TextAlign.center,
                style: TextStyles.mini.copyWith(color: colors.textLight),
              ),
          ],
        ),
        TextButton(
          onPressed: order.exportPdf,
          child: Text(
            s.photobookShareInstead,
            style: TextStyles.mini.copyWith(
              color: Theme.of(context).brightness == Brightness.dark
                  ? colors.green
                  : colors.greenDark,
            ),
          ),
        ),
      ],
    );
  }
}

class _Payment extends StatelessWidget {
  const _Payment(this.order);
  final BookOrder order;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final colors = context.componentColors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                s.photobookTotal,
                style: TextStyles.body.copyWith(color: colors.textLight),
              ),
            ),
            Text(
              order.amount,
              style: TextStyles.h1.copyWith(color: colors.textBase),
            ),
          ],
        ),
        const SizedBox(height: Spacing.lg),
        ButtonComponent(
          label: s.photobookContinue,
          onTap: order.run,
          isDisabled: !order.canOrder,
          shouldSurfaceExecutionStates: false,
        ),
      ],
    );
  }
}

String _failure(BookOrder order, StringsLocalizations s) {
  if (order.unavailable case final target?) {
    return s.photobookOriginalError(page: order.book.label(target.page, s));
  }
  return switch (order.error) {
    PrintError.invalidBook => s.photobookInvalidBook,
    PrintError.invalidTitle => s.photobookInvalidTitle,
    PrintError.network => s.photobookNetworkError,
    PrintError.busy => s.photobookBusyError,
    PrintError.expired => s.photobookExpired,
    PrintError.storage => s.photobookStorageError,
    PrintError.encoding => s.photobookEncodingError,
    PrintError.tooLarge => s.photobookTooLarge,
    PrintError.rejected => s.photobookRejected,
    null when order.openingFailed => s.photobookBrowserError,
    null => s.photobookFailed,
    PrintError.cancelled => s.photobookStopping,
  };
}

class _Preparation extends StatelessWidget {
  const _Preparation(this.order);
  final BookOrder order;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final s = context.strings;
    final wide = MediaQuery.orientationOf(context) == Orientation.landscape;
    final status = order.cancelling
        ? s.photobookStopping
        : switch (order.stage) {
            PrintStage.preparing => s.photobookPreparingPage(
              page: order.page,
              count: order.book.pages.length,
            ),
            PrintStage.uploading => s.photobookUploading(
              percent: order.percent,
            ),
            PrintStage.opening => s.photobookOpening,
            PrintStage.paymentReady => s.photobookPaymentReady,
            PrintStage.opened => s.photobookPaymentOpened,
            PrintStage.sharing => s.photobookSharing,
            PrintStage.pdfReady => s.photobookPdfReady,
            PrintStage.failed => _failure(order, s),
            PrintStage.review => s.photobookOrderTitle,
          };
    final hint = order.exporting
        ? s.photobookPdfHint
        : order.stage == PrintStage.preparing
        ? s.photobookPreparingHint
        : s.photobookUploadHint;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: SizedBox.square(
            dimension: wide ? 100 : 144,
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (order.running)
                  Positioned.fill(
                    child: CircularProgressIndicator(
                      value: order.progress,
                      strokeCap: StrokeCap.round,
                      color: colors.green,
                      backgroundColor: colors.strokeDark,
                    ),
                  ),
                _Cover(order, wide ? 72 : 104),
              ],
            ),
          ),
        ),
        SizedBox(height: wide ? Spacing.md : Spacing.xl),
        Text(
          status,
          textAlign: TextAlign.center,
          style: TextStyles.large.copyWith(color: colors.textBase),
        ),
        if (order.running &&
            (order.exporting || order.stage != PrintStage.sharing)) ...[
          const SizedBox(height: Spacing.xs),
          Text(
            hint,
            textAlign: TextAlign.center,
            style: TextStyles.mini.copyWith(color: colors.textLight),
          ),
        ],
        if (!order.running && order.copyFailed)
          Text(
            s.photobookShareError,
            textAlign: TextAlign.center,
            style: TextStyles.mini.copyWith(color: colors.warning),
          ),
        if (!wide) ...[
          const SizedBox(height: Spacing.xl),
          _PrintActions(order),
        ],
      ],
    );
  }
}

class _PrintActions extends StatelessWidget {
  const _PrintActions(this.order);
  final BookOrder order;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    Future<void> share() => order.shareCopy(shareButtonRect(context, null));
    if (order.stage == PrintStage.pdfReady) {
      return ButtonComponent(
        label: s.photobookSharePdf,
        onTap: share,
        shouldSurfaceExecutionStates: false,
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (order.running)
          ButtonComponent(
            key: const ValueKey("cancel"),
            label: s.cancel,
            variant: ButtonComponentVariant.secondary,
            isDisabled: order.cancelling,
            onTap: () {
              order.cancel();
              Navigator.pop(context);
            },
          )
        else ...[
          if (order.unavailable case final target?) ...[
            ButtonComponent(
              label: s.photobookGoPage(page: order.book.label(target.page, s)),
              onTap: () => Navigator.pop(context, target),
            ),
            const SizedBox(height: Spacing.sm),
          ],
          ButtonComponent(
            label: switch (order.stage) {
              PrintStage.paymentReady => s.photobookOpenPayment,
              PrintStage.opened => s.photobookReopen,
              _ => order.resumable ? s.photobookResume : s.retry,
            },
            variant: order.unavailable == null
                ? ButtonComponentVariant.primary
                : ButtonComponentVariant.secondary,
            onTap: order.retry,
            shouldSurfaceExecutionStates: false,
          ),
          if (order.canShareCopy)
            TextButton(onPressed: share, child: Text(s.photobookShareOrderPdf)),
          const SizedBox(height: Spacing.sm),
          ButtonComponent(
            label: s.done,
            variant: ButtonComponentVariant.secondary,
            onTap: () {
              Navigator.pop(context);
              order.reset();
            },
          ),
        ],
      ],
    );
  }
}
