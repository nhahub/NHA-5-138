import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/network/api_service.dart';
import '../../providers/app_state.dart';

class QuizScreen extends StatefulWidget {
  final GoalModel goal;
  final DailyTaskModel task;

  const QuizScreen({super.key, required this.goal, required this.task});

  @override
  State<QuizScreen> createState() => _QuizScreenState();
}

class _QuizScreenState extends State<QuizScreen> {
  QuizModel? _quiz;
  QuizResultModel? _result;
  bool _loading = true;
  bool _submitting = false;
  String? _error;

  final Map<String, int> _selectedMcqs = {};
  final Map<String, TextEditingController> _recallControllers = {};

  @override
  void initState() {
    super.initState();
    _loadQuiz();
  }

  @override
  void dispose() {
    for (final c in _recallControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadQuiz() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final appState = Provider.of<AppState>(context, listen: false);
    try {
      final quiz = await appState.generateQuizForGoal(
        widget.goal,
        topic: widget.task.title,
        numMcqs: 5,
        numRecall: 1,
      );
      for (final r in quiz.recallQuestions) {
        _recallControllers[r.questionId] = TextEditingController();
      }
      if (!mounted) return;
      setState(() {
        _quiz = quiz;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _submit() async {
    final quiz = _quiz;
    if (quiz == null || _submitting) return;
    setState(() => _submitting = true);

    final appState = Provider.of<AppState>(context, listen: false);
    final isArabic = appState.currentLanguage == 'Arabic';
    final recallAnswers = {
      for (final e in _recallControllers.entries)
        if (e.value.text.trim().isNotEmpty) e.key: e.value.text.trim(),
    };

    try {
      final result = await appState.submitQuiz(
        quiz,
        _selectedMcqs,
        recallAnswers: recallAnswers,
      );
      String? completionNote;
      if (!widget.task.isCompleted && !appState.isTaskLocked(widget.task)) {
        completionNote = await appState.toggleTask(widget.task.taskId);
      }
      if (!mounted) return;
      setState(() {
        _result = result;
        _submitting = false;
      });
      if (completionNote != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(completionNote), backgroundColor: AppColors.error),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isArabic
                  ? "نتيجتك: ${result.score}/${result.total} (${result.percentage}%)"
                  : "Score: ${result.score}/${result.total} (${result.percentage}%)",
            ),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString()), backgroundColor: AppColors.error),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final appState = Provider.of<AppState>(context);
    final isArabic = appState.currentLanguage == 'Arabic';
    final isDark = appState.isDarkMode;
    final cardColor = isDark ? const Color(0xFF111827) : Colors.white;
    final borderColor = isDark ? Colors.white.withValues(alpha: 0.12) : AppColors.border;
    final textColor = isDark ? Colors.white : AppColors.textPrimary;
    final subColor = isDark ? const Color(0xFF94A3B8) : AppColors.textSecondary;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new, size: 20, color: textColor),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          widget.task.title,
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17, color: textColor),
        ),
      ),
      body: _loading
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 16),
                  Text(
                    isArabic ? "جاري إعداد الاختبار من ملفاتك..." : "Generating quiz from your material...",
                    style: TextStyle(color: subColor),
                  ),
                ],
              ),
            )
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.error_outline, size: 48, color: AppColors.error),
                        const SizedBox(height: 12),
                        Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: textColor)),
                        const SizedBox(height: 16),
                        ElevatedButton(
                          onPressed: _loadQuiz,
                          child: Text(isArabic ? "إعادة المحاولة" : "Retry"),
                        ),
                      ],
                    ),
                  ),
                )
              : _buildQuizBody(
                  isArabic: isArabic,
                  isDark: isDark,
                  cardColor: cardColor,
                  borderColor: borderColor,
                  textColor: textColor,
                  subColor: subColor,
                ),
    );
  }

  Widget _buildQuizBody({
    required bool isArabic,
    required bool isDark,
    required Color cardColor,
    required Color borderColor,
    required Color textColor,
    required Color subColor,
  }) {
    final quiz = _quiz!;
    final result = _result;

    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (result != null)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 20),
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: AppColors.primary.withValues(alpha: 0.4)),
              ),
              child: Column(
                children: [
                  Text(
                    isArabic ? "نتيجة الاختبار" : "Quiz Result",
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: textColor),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    "${result.score} / ${result.total}  (${result.percentage}%)",
                    style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold, color: AppColors.primary),
                  ),
                ],
              ),
            ),

          for (var i = 0; i < quiz.mcqs.length; i++) ...[
            _buildMcqCard(
              index: i,
              mcq: quiz.mcqs[i],
              result: result == null
                  ? null
                  : result.mcqResults.cast<McqResultModel?>().firstWhere(
                        (r) => r?.questionId == quiz.mcqs[i].questionId,
                        orElse: () => null,
                      ),
              isDark: isDark,
              cardColor: cardColor,
              borderColor: borderColor,
              textColor: textColor,
              subColor: subColor,
            ),
            const SizedBox(height: 14),
          ],

          for (var i = 0; i < quiz.recallQuestions.length; i++) ...[
            _buildRecallCard(
              index: i,
              question: quiz.recallQuestions[i],
              review: result == null
                  ? null
                  : result.recallReview.cast<RecallReviewModel?>().firstWhere(
                        (r) => r?.questionId == quiz.recallQuestions[i].questionId,
                        orElse: () => null,
                      ),
              isArabic: isArabic,
              cardColor: cardColor,
              borderColor: borderColor,
              textColor: textColor,
              subColor: subColor,
            ),
            const SizedBox(height: 14),
          ],

          const SizedBox(height: 12),
          if (result == null)
            ElevatedButton(
              onPressed: _submitting ? null : _submit,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                minimumSize: const Size.fromHeight(52),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              ),
              child: _submitting
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : Text(
                      isArabic ? "تسليم الإجابات" : "Submit Quiz",
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white),
                    ),
            )
          else
            OutlinedButton(
              onPressed: () => Navigator.of(context).pop(),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(50),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              ),
              child: Text(isArabic ? "العودة" : "Back to Goal"),
            ),
          const SizedBox(height: 28),
        ],
      ),
    );
  }

  Widget _buildMcqCard({
    required int index,
    required McqModel mcq,
    required McqResultModel? result,
    required bool isDark,
    required Color cardColor,
    required Color borderColor,
    required Color textColor,
    required Color subColor,
  }) {
    final selected = _selectedMcqs[mcq.questionId];

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            "Q${index + 1}. ${mcq.question}",
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: textColor),
          ),
          const SizedBox(height: 12),
          for (var optIdx = 0; optIdx < mcq.options.length; optIdx++) ...[
            GestureDetector(
              onTap: result != null
                  ? null
                  : () => setState(() => _selectedMcqs[mcq.questionId] = optIdx),
              child: Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  color: _optionFill(
                    optIdx: optIdx,
                    selected: selected,
                    result: result,
                    isDark: isDark,
                  ),
                  border: Border.all(
                    color: _optionBorder(
                      optIdx: optIdx,
                      selected: selected,
                      result: result,
                      borderColor: borderColor,
                    ),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        mcq.options[optIdx],
                        style: TextStyle(color: textColor, fontSize: 14),
                      ),
                    ),
                    if (result != null && optIdx == result.correctOptionIndex)
                      const Icon(Icons.check_circle, color: AppColors.success, size: 18)
                    else if (result != null && optIdx == selected && !result.isCorrect)
                      const Icon(Icons.cancel, color: AppColors.error, size: 18),
                  ],
                ),
              ),
            ),
          ],
          if (result != null && result.explanation.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              result.explanation,
              style: TextStyle(fontSize: 12.5, color: subColor, fontStyle: FontStyle.italic),
            ),
          ],
        ],
      ),
    );
  }

  Color _optionFill({
    required int optIdx,
    required int? selected,
    required McqResultModel? result,
    required bool isDark,
  }) {
    if (result != null) {
      if (optIdx == result.correctOptionIndex) return AppColors.success.withValues(alpha: 0.16);
      if (optIdx == selected && !result.isCorrect) return AppColors.error.withValues(alpha: 0.16);
    } else if (optIdx == selected) {
      return AppColors.primary.withValues(alpha: 0.16);
    }
    return isDark ? Colors.white.withValues(alpha: 0.03) : const Color(0xFFF8FAFC);
  }

  Color _optionBorder({
    required int optIdx,
    required int? selected,
    required McqResultModel? result,
    required Color borderColor,
  }) {
    if (result != null) {
      if (optIdx == result.correctOptionIndex) return AppColors.success;
      if (optIdx == selected && !result.isCorrect) return AppColors.error;
    } else if (optIdx == selected) {
      return AppColors.primary;
    }
    return borderColor;
  }

  Widget _buildRecallCard({
    required int index,
    required RecallQuestionModel question,
    required RecallReviewModel? review,
    required bool isArabic,
    required Color cardColor,
    required Color borderColor,
    required Color textColor,
    required Color subColor,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            "${isArabic ? 'سؤال مقالي' : 'Short Answer'} ${index + 1}: ${question.question}",
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: textColor),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _recallControllers[question.questionId],
            enabled: review == null,
            maxLines: 3,
            style: TextStyle(color: textColor),
            decoration: InputDecoration(
              hintText: isArabic ? "اكتب إجابتك هنا..." : "Write your answer...",
              hintStyle: TextStyle(color: subColor),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
          if (review != null && review.modelAnswer.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              "${isArabic ? 'الإجابة النموذجية:' : 'Model answer:'} ${review.modelAnswer}",
              style: const TextStyle(color: AppColors.success, fontSize: 13, fontWeight: FontWeight.w500),
            ),
          ],
        ],
      ),
    );
  }
}
