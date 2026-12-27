import 'package:flutter/material.dart';
import '../services/tailscale_service.dart';
import '../utils/haptics.dart';
import 'expressive.dart';
import 'overlay_toast.dart';

/// Compact header pill that toggles the Tailscale Android VPN on or off.
/// Hidden automatically when Tailscale is not installed or on non-Android platforms.
class TailscaleTogglePill extends StatelessWidget {
  const TailscaleTogglePill({super.key});

  Future<void> _toggle(BuildContext context, TailscaleService ts) async {
    if (ts.busy) return;
    Haptics.light();
    final turningOn = !ts.connected;
    final ok = await ts.toggle();
    if (!context.mounted) return;
    if (!ok) {
      showOverlayToast(
        context,
        turningOn
            ? 'Tailscale didn\'t connect. Open the Tailscale app to check it\'s signed in.'
            : 'Tailscale didn\'t turn off. Try again from the Tailscale app.',
        icon: Icons.vpn_key_off_rounded,
      );
      return;
    }
    showOverlayToast(
      context,
      turningOn ? 'Tailscale is on' : 'Tailscale is off',
      icon: turningOn ? Icons.vpn_lock_rounded : Icons.vpn_key_off_rounded,
    );
  }

  @override
  Widget build(BuildContext context) {
    final ts = TailscaleService();
    return ListenableBuilder(
      listenable: ts,
      builder: (context, _) {
        if (!ts.installed) return const SizedBox.shrink();
        final cs = Theme.of(context).colorScheme;
        final connected = ts.connected;
        final busy = ts.busy;
        final color = busy
            ? Colors.orange
            : connected
                ? Colors.green
                : cs.onSurfaceVariant;
        final bg = busy
            ? Colors.orange.withValues(alpha: 0.14)
            : connected
                ? Colors.green.withValues(alpha: 0.14)
                : cs.onSurface.withValues(alpha: 0.06);
        final border = busy
            ? Colors.orange.withValues(alpha: 0.4)
            : connected
                ? Colors.green.withValues(alpha: 0.4)
                : cs.onSurface.withValues(alpha: 0.1);

        return Semantics(
          button: true,
          label: connected
              ? 'Tailscale is on. Tap to turn it off.'
              : 'Tailscale is off. Tap to turn it on.',
          child: Tooltip(
            message: connected ? 'Tailscale on (tap to disconnect)' : 'Tailscale off (tap to connect)',
            child: Material(
              color: bg,
              borderRadius: BorderRadius.circular(20),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: busy ? null : () => _toggle(context, ts),
                borderRadius: BorderRadius.circular(20),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: border),
                  ),
                  child: SizedBox(
                    height: 20,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (busy)
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: AdaptiveSpinner(
                              strokeWidth: 1.8,
                              color: Colors.orange,
                            ),
                          )
                        else
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: connected
                                  ? Colors.green
                                  : cs.onSurfaceVariant.withValues(alpha: 0.4),
                            ),
                          ),
                        const SizedBox(width: 5),
                        Icon(
                          connected
                              ? Icons.vpn_lock_rounded
                              : Icons.vpn_key_off_rounded,
                          size: 16,
                          color: color,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
