import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/network/api_service.dart';
import '../../providers/app_state.dart';
import '../quiz/quiz_screen.dart';

class GoalDetailsScreen extends StatefulWidget {
  final GoalModel goal;

  const GoalDetailsScreen({super.key, required this.goal});

  @override
  State<GoalDetailsScreen> createState() => _GoalDetailsScreenState();
}

class _GoalDetailsScreenState extends State<GoalDetailsScreen> {
  bool _isGeneratingAi = false;
  bool _isAttachingFile = false;

  Future<void> _handleAttachStudyFile() async {
    final appState = Provider.of<AppState>(context, listen: false);
    final isArabic = appState.currentLanguage == 'Arabic';
    final messenger = ScaffoldMessenger.of(context);

    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['pdf', 'txt', 'md'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.single;
      final bytes = file.bytes;
      if (bytes == null || bytes.isEmpty) return;

      setState(() => _isAttachingFile = true);
      await appState.attachFileToGoal(
        goalId: widget.goal.goalId,
        fileName: file.name,
        bytes: bytes,
      );
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(isArabic ? "تم إرفاق وفهرسة: ${file.name}" : "Attached & indexed: ${file.name}"),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text(e.toString()), backgroundColor: AppColors.error),
        );
      }
    } finally {
      if (mounted) setState(() => _isAttachingFile = false);
    }
  }

  Future<void> _handleGenerateAiPlan() async {
    setState(() => _isGeneratingAi = true);
    final appState = Provider.of<AppState>(context, listen: false);
    final isArabic = appState.currentLanguage == 'Arabic';

    try {
      await appState.generateAiPlan(widget.goal.goalId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isArabic 
                  ? "تم توليد خطة الذكاء الاصطناعي من ملفاتك!"
                  : "AI plan generated from your study files!",
            ),
            behavior: SnackBarBehavior.floating,
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(isArabic ? "خطأ في التوليد: ${e.toString()}" : "Generation error: ${e.toString()}"),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isGeneratingAi = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final appState = Provider.of<AppState>(context);
    final isArabic = appState.currentLanguage == 'Arabic';
    final isDark = appState.isDarkMode;
    final cardColor = isDark ? AppColors.darkCard : Colors.white;
    final borderColor = isDark ? AppColors.darkCardBorder : AppColors.border;
    final textColor = isDark ? Colors.white : AppColors.textPrimary;
    final secondaryColor = isDark ? const Color(0xFF94A3B8) : AppColors.textSecondary;

    // Find the latest goal state in AppState
    final liveGoal = appState.goals.firstWhere(
      (g) => g.goalId == widget.goal.goalId,
      orElse: () => widget.goal,
    );
    final tasks = List<DailyTaskModel>.of(liveGoal.tasks)..sort(compareDailyTasks);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new_rounded, size: 20, color: textColor),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          liveGoal.title,
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18, color: textColor),
        ),
        actions: [
          IconButton(
            icon: Icon(Icons.more_vert_rounded, color: textColor),
            onPressed: () {
              showModalBottomSheet(
                context: context,
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
                ),
                builder: (_) => Container(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ListTile(
                        leading: const Icon(Icons.edit_outlined),
                        title: Text(isArabic ? 'تعديل تفاصيل الهدف' : 'Edit Goal Details'),
                        onTap: () => Navigator.pop(context),
                      ),
                      ListTile(
                        leading: const Icon(Icons.share_outlined),
                        title: Text(isArabic ? 'مشاركة التقدم في التحدي الاجتماعي' : 'Share Progress to Social Challenge'),
                        onTap: () => Navigator.pop(context),
                      ),
                      ListTile(
                        leading: const Icon(Icons.delete_outline, color: AppColors.error),
                        title: Text(isArabic ? 'أرشفة الهدف' : 'Archive Goal', style: const TextStyle(color: AppColors.error)),
                        onTap: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Progress Hero Card
                Container(
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        Color(0xFF3730A3),
                        Color(0xFF4F46E5),
                        Color(0xFF2563EB),
                      ],
                    ),
                    borderRadius: BorderRadius.circular(24),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.primary.withValues(alpha: isDark ? 0.35 : 0.24),
                        blurRadius: 20,
                        offset: const Offset(0, 10),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text(
                                isArabic
                                    ? "${liveGoal.completedDays} / ${liveGoal.durationDays} يوم مكتمل"
                                    : "${liveGoal.completedDays} / ${liveGoal.durationDays} Days Done",
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              isArabic
                                  ? "إنجاز الخطة ${(liveGoal.progressPercentage * 100).toInt()}%"
                                  : "${(liveGoal.progressPercentage * 100).toInt()}% Roadmap Complete",
                              style: const TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 12),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: LinearProgressIndicator(
                                value: liveGoal.progressPercentage,
                                backgroundColor: Colors.white.withValues(alpha: 0.22),
                                valueColor: const AlwaysStoppedAnimation<Color>(Colors.white),
                                minHeight: 8,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 18),
                      SizedBox(
                        width: 64,
                        height: 64,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            CircularProgressIndicator(
                              value: liveGoal.progressPercentage,
                              strokeWidth: 6,
                              backgroundColor: Colors.white.withValues(alpha: 0.2),
                              valueColor: const AlwaysStoppedAnimation<Color>(Colors.white),
                            ),
                            Text(
                              "${(liveGoal.progressPercentage * 100).toInt()}%",
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 14),

                // Streak & XP Badges Row
                Row(
                  children: [
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                        decoration: BoxDecoration(
                          color: cardColor,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: borderColor),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Text('🔥', style: TextStyle(fontSize: 18)),
                            const SizedBox(width: 8),
                            Text(
                              isArabic
                                  ? "${appState.currentStreak} أيام متتالية"
                                  : "${appState.currentStreak} Day Streak",
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                                color: textColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                        decoration: BoxDecoration(
                          color: cardColor,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: borderColor),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Text('⭐', style: TextStyle(fontSize: 18)),
                            const SizedBox(width: 8),
                            Text(
                              "${appState.totalXP} XP",
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                                color: textColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 22),

                // Grounded RAG info badge or Attach File prompt
                if (liveGoal.attachedPdf != null && liveGoal.learningFileIds.isNotEmpty)
                  Container(
                    margin: const EdgeInsets.only(bottom: 20),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xFF172554).withValues(alpha: 0.45) : const Color(0xFFEFF6FF),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: isDark ? const Color(0xFF3B82F6).withValues(alpha: 0.4) : const Color(0xFFBFDBFE),
                      ),
                    ),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: AppColors.primary.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(Icons.auto_awesome_rounded, color: AppColors.primary, size: 18),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            isArabic
                                ? "مستند إلى: ${liveGoal.attachedPdf}"
                                : "Grounded in: ${liveGoal.attachedPdf}",
                            style: TextStyle(
                              fontSize: 12.5,
                              color: isDark ? const Color(0xFFBFDBFE) : const Color(0xFF1E40AF),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: _isAttachingFile ? null : _handleAttachStudyFile,
                          style: TextButton.styleFrom(
                            minimumSize: Size.zero,
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          ),
                          child: Text(
                            isArabic ? "تغيير" : "Change",
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  Container(
                    margin: const EdgeInsets.only(bottom: 20),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xFF1E293B) : const Color(0xFFFFFBEB),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: const Color(0xFFF59E0B).withValues(alpha: 0.45)),
                    ),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF59E0B).withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(Icons.upload_file_rounded, color: Color(0xFFD97706), size: 20),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            isArabic
                                ? "لم يُرفق ملف — سيقترح الذكاء الاصطناعي خطة مخصصة لهدفك، أو يمكنك إرفاق ملف."
                                : "No file attached — AI will suggest a tailored plan for your goal, or attach a file.",
                            style: TextStyle(fontSize: 12.5, color: textColor, fontWeight: FontWeight.w500),
                          ),
                        ),
                        const SizedBox(width: 10),
                        ElevatedButton(
                          onPressed: _isAttachingFile ? null : _handleAttachStudyFile,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.primary,
                            minimumSize: const Size(0, 38),
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          child: _isAttachingFile
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                )
                              : Text(
                                  isArabic ? "إرفاق ملف" : "Attach File",
                                  style: const TextStyle(fontSize: 12, color: Colors.white, fontWeight: FontWeight.bold),
                                ),
                        ),
                      ],
                    ),
                  ),

                // Study Plan Roadmap Header
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      isArabic ? "خطة الدراسة (موضوع + اختبار يومياً)" : "Learning Roadmap (Topic + Quiz / Day)",
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: textColor,
                      ),
                    ),
                    if (tasks.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: AppColors.primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          isArabic ? "${tasks.length} مراحل" : "${tasks.length} steps",
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppColors.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 16),

                // Connected Roadmap Timeline
                if (tasks.isEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 20),
                    decoration: BoxDecoration(
                      color: cardColor,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: borderColor),
                    ),
                    child: Center(
                      child: Column(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: AppColors.primary.withValues(alpha: 0.12),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(Icons.route_rounded, size: 30, color: AppColors.primary),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            isArabic ? "خطة التعلم جاهزة للتوليد" : "Your study roadmap is ready to craft",
                            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: textColor),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            isArabic
                                ? "اضغط بالأسفل ليقترح لك الذكاء الاصطناعي خطة يومية مع اختبارات"
                                : "Tap below to let AI generate daily topics & quizzes",
                            textAlign: TextAlign.center,
                            style: TextStyle(color: secondaryColor, fontSize: 12.5),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  ListView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: tasks.length,
                    itemBuilder: (context, index) {
                      final task = tasks[index];
                      final isLast = index == tasks.length - 1;
                      final isQuiz = task.kind == 'quiz';
                      final isLocked = appState.isTaskLocked(task);
                      final today = formatDate(DateTime.now());
                      final isToday = task.date == today || (task.date == null && task.dayNumber == 1);
                      final stepColor = task.isCompleted
                          ? AppColors.success
                          : isLocked
                              ? AppColors.textMuted
                              : (isQuiz ? const Color(0xFFF59E0B) : AppColors.primary);

                      return IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // Left Timeline Rail
                            SizedBox(
                              width: 38,
                              child: Column(
                                children: [
                                  GestureDetector(
                                    onTap: () async {
                                      final messenger = ScaffoldMessenger.of(context);
                                      final error = await appState.toggleTask(task.taskId);
                                      if (error != null) {
                                        messenger.showSnackBar(
                                          SnackBar(content: Text(error), backgroundColor: AppColors.error),
                                        );
                                      }
                                    },
                                    child: AnimatedContainer(
                                      duration: const Duration(milliseconds: 220),
                                      width: 30,
                                      height: 30,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: task.isCompleted
                                            ? AppColors.success
                                            : isLocked
                                                ? cardColor
                                                : stepColor.withValues(alpha: 0.16),
                                        border: Border.all(
                                          color: task.isCompleted
                                              ? AppColors.success
                                              : isLocked
                                                  ? AppColors.textMuted.withValues(alpha: 0.45)
                                                  : stepColor,
                                          width: 2,
                                        ),
                                        boxShadow: !task.isCompleted && !isLocked
                                            ? [
                                                BoxShadow(
                                                  color: stepColor.withValues(alpha: 0.28),
                                                  blurRadius: 8,
                                                ),
                                              ]
                                            : null,
                                      ),
                                      child: task.isCompleted
                                          ? const Icon(Icons.check_rounded, size: 17, color: Colors.white)
                                          : isLocked
                                              ? const Icon(Icons.lock_outline_rounded, size: 15, color: AppColors.textMuted)
                                              : Icon(
                                                  isQuiz ? Icons.quiz_rounded : Icons.menu_book_rounded,
                                                  size: 15,
                                                  color: stepColor,
                                                ),
                                    ),
                                  ),
                                  if (!isLast)
                                    Expanded(
                                      child: Container(
                                        width: 2.5,
                                        margin: const EdgeInsets.symmetric(vertical: 4),
                                        decoration: BoxDecoration(
                                          color: task.isCompleted
                                              ? AppColors.success.withValues(alpha: 0.45)
                                              : borderColor,
                                          borderRadius: BorderRadius.circular(2),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 10),
                            // Right Step Card
                            Expanded(
                              child: Container(
                                margin: EdgeInsets.only(bottom: isLast ? 0 : 12),
                                decoration: BoxDecoration(
                                  color: cardColor,
                                  borderRadius: BorderRadius.circular(18),
                                  border: Border.all(
                                    color: task.isCompleted
                                        ? AppColors.success.withValues(alpha: 0.4)
                                        : (isToday || !isLocked)
                                            ? stepColor.withValues(alpha: 0.5)
                                            : borderColor,
                                    width: !task.isCompleted && !isLocked ? 1.5 : 1.0,
                                  ),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Wrap(
                                        spacing: 6,
                                        runSpacing: 4,
                                        crossAxisAlignment: WrapCrossAlignment.center,
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                            decoration: BoxDecoration(
                                              color: isToday
                                                  ? AppColors.primary.withValues(alpha: 0.14)
                                                  : (isDark ? Colors.white.withValues(alpha: 0.06) : const Color(0xFFF1F5F9)),
                                              borderRadius: BorderRadius.circular(8),
                                            ),
                                            child: Text(
                                              task.date != null
                                                  ? (isArabic ? "اليوم ${task.dayNumber} • ${task.date}" : "Day ${task.dayNumber} • ${task.date}")
                                                  : (isArabic ? "اليوم ${task.dayNumber}" : "Day ${task.dayNumber}"),
                                              style: TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.bold,
                                                color: isToday ? AppColors.primary : secondaryColor,
                                              ),
                                            ),
                                          ),
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                            decoration: BoxDecoration(
                                              color: (isQuiz ? const Color(0xFFF59E0B) : const Color(0xFF10B981))
                                                  .withValues(alpha: 0.14),
                                              borderRadius: BorderRadius.circular(8),
                                            ),
                                            child: Text(
                                              isQuiz
                                                  ? (isArabic ? "📝 اختبار" : "📝 Quiz")
                                                  : (isArabic ? "📖 موضوع" : "📖 Topic"),
                                              style: TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w700,
                                                color: isQuiz ? const Color(0xFFD97706) : const Color(0xFF059669),
                                              ),
                                            ),
                                          ),
                                          Text(
                                            isArabic ? "⏱ ${task.durationMinutes} د" : "⏱ ${task.durationMinutes}m",
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: secondaryColor,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        task.title,
                                        style: TextStyle(
                                          fontSize: 15.5,
                                          fontWeight: FontWeight.w700,
                                          color: task.isCompleted ? AppColors.textMuted : textColor,
                                          decoration: task.isCompleted ? TextDecoration.lineThrough : null,
                                        ),
                                      ),
                                      if (task.description.isNotEmpty) ...[
                                        const SizedBox(height: 5),
                                        Text(
                                          task.description,
                                          style: TextStyle(fontSize: 13, height: 1.4, color: secondaryColor),
                                        ),
                                      ],
                                      if (task.sourceRefs.isNotEmpty) ...[
                                        const SizedBox(height: 8),
                                        Text(
                                          task.sourceRefs.join(' • '),
                                          style: const TextStyle(
                                            fontSize: 11,
                                            color: AppColors.primary,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                      if (isQuiz) ...[
                                        const SizedBox(height: 10),
                                        TextButton.icon(
                                          style: TextButton.styleFrom(
                                            minimumSize: Size.zero,
                                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                                            backgroundColor: isLocked
                                                ? AppColors.textMuted.withValues(alpha: 0.12)
                                                : const Color(0xFFF59E0B).withValues(alpha: 0.16),
                                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                          ),
                                          onPressed: () {
                                            final lockReason = appState.taskLockReason(task);
                                            if (lockReason != null) {
                                              ScaffoldMessenger.of(context).showSnackBar(
                                                SnackBar(content: Text(lockReason), backgroundColor: AppColors.error),
                                              );
                                              return;
                                            }
                                            Navigator.of(context).push(
                                              MaterialPageRoute(
                                                builder: (_) => QuizScreen(goal: liveGoal, task: task),
                                              ),
                                            );
                                          },
                                          icon: Icon(
                                            isLocked ? Icons.lock_outline_rounded : Icons.quiz_rounded,
                                            size: 16,
                                            color: isLocked ? AppColors.textMuted : const Color(0xFFD97706),
                                          ),
                                          label: Text(
                                            isLocked
                                                ? (isArabic ? "الاختبار مقفل" : "Quiz Locked")
                                                : (isArabic ? "ابدأ الاختبار" : "Take Quiz"),
                                            style: TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w800,
                                              color: isLocked ? AppColors.textMuted : const Color(0xFFD97706),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),

                const SizedBox(height: 28),

                // "Generate AI Plan" Gradient CTA Button
                Container(
                  width: double.infinity,
                  decoration: BoxDecoration(
                    gradient: _isGeneratingAi
                        ? null
                        : const LinearGradient(
                            colors: [Color(0xFF4F46E5), Color(0xFF2563EB)],
                          ),
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: _isGeneratingAi
                        ? null
                        : [
                            BoxShadow(
                              color: AppColors.primary.withValues(alpha: 0.3),
                              blurRadius: 14,
                              offset: const Offset(0, 6),
                            ),
                          ],
                  ),
                  child: ElevatedButton(
                    onPressed: _isGeneratingAi ? null : _handleGenerateAiPlan,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _isGeneratingAi ? AppColors.primary : Colors.transparent,
                      shadowColor: Colors.transparent,
                      minimumSize: const Size.fromHeight(54),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                    ),
                    child: _isGeneratingAi
                        ? Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const SizedBox(
                                height: 20,
                                width: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Text(
                                isArabic ? "جاري توليد خطة الذكاء الاصطناعي..." : "Generating AI Plan...",
                                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Colors.white),
                              ),
                            ],
                          )
                        : Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Icon(Icons.auto_awesome_rounded, size: 20, color: Colors.white),
                              const SizedBox(width: 8),
                              Text(
                                tasks.isEmpty
                                    ? (isArabic ? "توليد خطة بالذكاء الاصطناعي" : "Generate AI Plan")
                                    : (isArabic ? "إعادة توليد الخطة بالذكاء الاصطناعي" : "Regenerate AI Plan"),
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                  ),
                ),

                const SizedBox(height: 36),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
