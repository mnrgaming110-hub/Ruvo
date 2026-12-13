import 'package:material_ui/material_ui.dart';

import '../ruvo_theme.dart';

class RuvoOnboardingStep {
  const RuvoOnboardingStep({
    required this.title,
    required this.subtitle,
    required this.completed,
    this.onTap,
  });

  final String title;
  final String subtitle;
  final bool completed;
  final VoidCallback? onTap;
}

class RuvoOnboardingChecklistCard extends StatelessWidget {
  const RuvoOnboardingChecklistCard({
    super.key,
    required this.steps,
    this.onDismiss,
  });

  final List<RuvoOnboardingStep> steps;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final doneCount = steps.where((s) => s.completed).length;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: RuvoColors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: RuvoColors.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  "Let's get started!",
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                    color: RuvoColors.text,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: RuvoColors.orangeSoft,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '$doneCount/${steps.length}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 11,
                    color: RuvoColors.orange,
                  ),
                ),
              ),
              if (onDismiss != null)
                IconButton(
                  tooltip: 'Dismiss checklist',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                  onPressed: onDismiss,
                  icon: const Icon(
                    Icons.close_rounded,
                    size: 18,
                    color: RuvoColors.muted,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < steps.length; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            _OnboardingStepRow(step: steps[i]),
          ],
        ],
      ),
    );
  }
}

class _OnboardingStepRow extends StatelessWidget {
  const _OnboardingStepRow({required this.step});

  final RuvoOnboardingStep step;

  @override
  Widget build(BuildContext context) {
    final bg = step.completed ? RuvoColors.greenSoft : RuvoColors.surfaceTint;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: step.onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Icon(
              step.completed
                  ? Icons.check_circle_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 20,
              color: step.completed ? RuvoColors.green : RuvoColors.muted,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    step.title,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                      color: RuvoColors.text,
                      decoration: step.completed
                          ? TextDecoration.lineThrough
                          : null,
                    ),
                  ),
                  Text(
                    step.subtitle,
                    style: const TextStyle(
                      fontSize: 11,
                      color: RuvoColors.muted,
                    ),
                  ),
                ],
              ),
            ),
            if (!step.completed && step.onTap != null)
              const Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: RuvoColors.muted,
              ),
          ],
        ),
      ),
    );
  }
}
