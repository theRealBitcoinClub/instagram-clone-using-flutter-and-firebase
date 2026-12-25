import 'package:any_link_preview/any_link_preview.dart';
import 'package:flutter/material.dart';

class PreviewUrlWidget extends StatelessWidget {
  final String url;

  const PreviewUrlWidget({Key? key, required this.url}) : super(key: key);

  static const double _previewHeight = 100;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textTheme = theme.textTheme;

    return SizedBox(
      width: double.infinity,
      height: _previewHeight,
      child: Container(
        decoration: BoxDecoration(color: colorScheme.surface),
        child: ClipRRect(
          child: AnyLinkPreview(
            link: url,
            displayDirection: UIDirection.uiDirectionHorizontal,
            backgroundColor: colorScheme.surface,
            borderRadius: 0,
            removeElevation: true,
            boxShadow: const [],
            cache: const Duration(days: 1),
            showMultimedia: true,
            bodyMaxLines: 3,
            bodyTextOverflow: TextOverflow.ellipsis,
            titleStyle: textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.bold,
              color: colorScheme.onSurface,
            ),
            bodyStyle: textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurface.withOpacity(0.7),
            ),
            placeholderWidget: _buildLoadingWidget(colorScheme, textTheme),
            errorWidget: _buildErrorWidget(colorScheme, textTheme),
          ),
        ),
      ),
    );
  }

  Widget _buildLoadingWidget(ColorScheme colorScheme, TextTheme textTheme) {
    // Height matches the outer preview height to avoid any layout shift.
    return SizedBox(
      width: double.infinity,
      height: _previewHeight,
      child: Container(
        color: colorScheme.surfaceVariant,
        child: Center(
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation<Color>(colorScheme.primary),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                "Loading preview...",
                style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildErrorWidget(ColorScheme colorScheme, TextTheme textTheme) {
    return SizedBox(
      width: double.infinity,
      height: _previewHeight,
      child: Container(
        color: colorScheme.surfaceVariant,
        child: Center(
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.error_outline, color: colorScheme.onSurface.withAlpha(153), size: 24),
              const SizedBox(width: 8),
              Text(
                "Could not load preview",
                style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurface),
              ),
            ],
          ),
        ),
      ),
    );
  }
}