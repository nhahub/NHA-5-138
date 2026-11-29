import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/network/api_service.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Central Reactive State Provider managing authentication, gamification, goals, tasks, and streaks.
class AppState extends ChangeNotifier {
  final ApiService _apiService;

  /// [apiService] is injectable for tests; the app uses the build-time configuration
  /// (`API_MODE`, `API_BASE_URL`, `AI_BASE_URL`, see `lib/core/config/api_config.dart`).
  AppState({ApiService? apiService}) : _apiService = apiService ?? ApiService() {
    _initializeData();
  }

  /// Last API error message (cleared by the next successful sync).
  String? _lastError;
  String? get lastError => _lastError;
  
  // ==========================================
  // 🔊 إعدادات الصوتيات والاهتزاز واللغة
  // ==========================================
  bool isSoundEnabled = true;
  bool isHapticEnabled = true;
  String _currentLanguage = 'English'; // القيمة الافتراضية
  
  String get currentLanguage => _currentLanguage;

  final AudioPlayer _audioPlayer = AudioPlayer();

  // دالة تشغيل صوت النجاح
  Future<void> playSuccessSound() async {
    if (isSoundEnabled) {
      try {
        await _audioPlayer.play(AssetSource('sounds/success.mp3'));
      } catch (e) {
        print("Error playing sound: $e");
      }
    }
  }

  // دالة تشغيل الاهتزاز اللمسي
  void triggerHaptic() {
    if (isHapticEnabled) {
      HapticFeedback.lightImpact();
    }
  }

  // التبديل بين تشغيل/إيقاف الأصوات
  void toggleSoundEffects(bool value) {
    isSoundEnabled = value;
    notifyListeners();
  }

  // التبديل بين تشغيل/إيقاف الاهتزاز
  void toggleHapticFeedback(bool value) {
    isHapticEnabled = value;
    notifyListeners();
  }

  // تحديث لغة التطبيق
  void setLanguage(String lang) {
    _currentLanguage = lang;
    notifyListeners();
  }
  // ==========================================

  /// مسح تحدي بواسطة الـ ID
  void deleteChallenge(String challengeId) {
    _challenges.removeWhere((c) => c.challengeId == challengeId);
    notifyListeners();
  }

  UserModel _user = UserModel(
    userId: '',
    name: '',
    email: '',
  );

  bool _isLoggedIn = false;
  ThemeMode _themeMode = ThemeMode.dark; 
  int _currentStreak = 0; // يبدأ من الصفر
  int _longestStreak = 0;
  int _totalXP = 0; // يبدأ من الصفر
  bool _isLoading = false;

  List<GoalModel> _goals = []; // قائمة أهداف فارغة تماماً
  GoalModel? _activeGoal;
  
  // Challenges come from the API (own challenges in backend mode, sample challenges in demo mode).
  List<ChallengeModel> _challenges = [];

  List<BadgeModel> _badges = [];
  List<Map<String, dynamic>> _notifications = [];
  bool _pendingWelcomeNotification = false;

  // متغيرات خاصة بالبحث والفلترة في صفحة التحديات
  String _challengeSearchQuery = '';
  String _selectedChallengeFilter = 'All';

  // Getters
  UserModel get user => _user;
  bool get isLoggedIn => _isLoggedIn;
  ThemeMode get themeMode => _themeMode;
  bool get isDarkMode => _themeMode == ThemeMode.dark;
  int get currentStreak => _currentStreak;
  int get longestStreak => _longestStreak;
  int get totalXP => _totalXP;
  bool get isLoading => _isLoading;
  List<GoalModel> get goals => _goals;
  GoalModel? get activeGoal => _activeGoal;
  List<BadgeModel> get badges => _badges;
  List<Map<String, dynamic>> get notifications => List.unmodifiable(_notifications);
  bool get hasUnreadNotifications => _notifications.any((n) => n['read'] != true);
  bool get pendingWelcomeNotification => _pendingWelcomeNotification;

  void clearPendingWelcome() {
    _pendingWelcomeNotification = false;
  }

  void markNotificationsRead() {
    for (final n in _notifications) {
      n['read'] = true;
    }
    notifyListeners();
  }
  List<DailyTaskModel> get todayTasks {
    final goal = activeGoal;
    if (goal == null || goal.tasks.isEmpty) return const [];
    final today = formatDate(DateTime.now());
    final ordered = List<DailyTaskModel>.of(goal.tasks)..sort(compareDailyTasks);

    DailyTaskModel? nextTask;
    for (final t in ordered) {
      if (!t.isCompleted && (t.date == null || t.date!.compareTo(today) <= 0)) {
        nextTask = t;
        break;
      }
    }
    if (nextTask != null) {
      return ordered
          .where((t) =>
              t.dayNumber == nextTask!.dayNumber &&
              (nextTask.date == null || t.date == nextTask.date))
          .toList();
    }
    final completedToday = ordered.where((t) => t.date == today).toList();
    if (completedToday.isNotEmpty) return completedToday;
    final firstDay = ordered.first.dayNumber;
    return ordered.where((t) => t.dayNumber == firstDay).toList();
  }

  /// True once the user has already completed a topic/task today.
  bool get hasCompletedTopicToday {
    final today = formatDate(DateTime.now());
    if (_apiService.config.isDemo && _apiService.demoLastCompletedDate == today) {
      return true;
    }
    return _goals.any((g) => g.tasks.any((t) => t.isCompleted && t.date == today));
  }

  /// Same-day paired quiz can still be completed on the same calendar day as its topic.
  bool _isSameDayPairedQuizUnlocked(DailyTaskModel task) {
    if (task.kind != 'quiz') return false;
    final goal = _goalForTask(task);
    if (goal == null) return false;
    return goal.tasks.any(
      (t) => t.isCompleted && t.kind != 'quiz' && t.dayNumber == task.dayNumber,
    );
  }

  GoalModel? _goalForTask(DailyTaskModel task) {
    for (final g in _goals) {
      if (g.goalId == task.goalId || g.tasks.any((t) => t.taskId == task.taskId)) {
        return g;
      }
    }
    return null;
  }

  bool hasIncompletePriorTask(DailyTaskModel task) {
    final goal = _goalForTask(task);
    if (goal == null) return false;
    final ordered = List<DailyTaskModel>.of(goal.tasks)..sort(compareDailyTasks);
    for (final prev in ordered) {
      if (prev.taskId == task.taskId) break;
      if (!prev.isCompleted) return true;
    }
    return false;
  }

  /// Returns a localized lock reason if [task] cannot be started/completed yet, or null if unlocked.
  String? taskLockReason(DailyTaskModel task) {
    if (task.isCompleted) return null;
    final isArabic = _currentLanguage == 'Arabic';
    if (hasIncompletePriorTask(task)) {
      return isArabic
          ? 'يجب إنهاء الموضوع أو الاختبار السابق أولاً قبل فتح هذه الخطوة.'
          : 'Finish the previous topic or quiz before unlocking this step.';
    }
    final today = formatDate(DateTime.now());
    if (task.date != null && task.date!.compareTo(today) > 0) {
      return isArabic
          ? 'هذا اليوم لم يبدأ بعد — سيُفتح تلقائياً بعد الساعة 12 منتصف الليل في يومه (${task.date}).'
          : 'This day has not started yet — unlocks after midnight on ${task.date}.';
    }
    if (hasCompletedTopicToday && !_isSameDayPairedQuizUnlocked(task)) {
      return isArabic
          ? 'أتممت موضوع واختبار اليوم بالفعل! يُفتح اليوم التالي بعد الساعة 12 منتصف الليل.'
          : 'You already completed today\'s session! Come back after midnight for the next day.';
    }
    return null;
  }

  /// Tasks with incomplete prerequisites, future dates, or after today's single topic is done are locked.
  bool isTaskLocked(DailyTaskModel task) => taskLockReason(task) != null;

  // Getters للبحث والفلترة
  String get challengeSearchQuery => _challengeSearchQuery;
  String get selectedChallengeFilter => _selectedChallengeFilter;

  // قائمة التحديات المفلترة والمعربة ديناميكياً بناءً على اللغة المختارة
  List<ChallengeModel> get challenges {
    final isArabic = _currentLanguage == 'Arabic';

    return _challenges.where((c) {
      final matchesSearch = c.title.toLowerCase().contains(_challengeSearchQuery.toLowerCase()) ||
          (isArabic && _getTranslatedTitle(c.title).toLowerCase().contains(_challengeSearchQuery.toLowerCase()));
      
      final matchesFilter = _selectedChallengeFilter == 'All' || 
          c.goalType.toLowerCase() == _selectedChallengeFilter.toLowerCase() ||
          (isArabic && _translateCategoryToEnglish(_selectedChallengeFilter).toLowerCase() == c.goalType.toLowerCase());
      
      return matchesSearch && matchesFilter;
    }).map((c) {
      if (isArabic) {
        return ChallengeModel(
          challengeId: c.challengeId,
          title: _getTranslatedTitle(c.title),
          rewardXp: c.rewardXp,
          isJoined: c.isJoined,
          goalType: _getTranslatedCategory(c.goalType),
          participantCount: c.participantCount,
          daysLeft: c.daysLeft,
        );
      }
      return c;
    }).toList();
  }

  // دوال مساعدة لترجمة العناوين والتصنيفات للعربية
  String _getTranslatedTitle(String englishTitle) {
    if (englishTitle == 'Morning Reading Club') return 'نادي القراءة الصباحي';
    if (englishTitle == '30-Day Coding Sprint') return 'سباق البرمجة لـ 30 يوماً';
    return englishTitle;
  }

  String _getTranslatedCategory(String englishCategory) {
    if (englishCategory.toLowerCase() == 'reading') return 'قراءة';
    if (englishCategory.toLowerCase() == 'coding') return 'برمجة';
    if (englishCategory.toLowerCase() == 'general') return 'عام';
    return englishCategory;
  }

  String _translateCategoryToEnglish(String arabicCategory) {
    if (arabicCategory == 'قراءة') return 'Reading';
    if (arabicCategory == 'برمجة') return 'Coding';
    if (arabicCategory == 'عام') return 'General';
    if (arabicCategory == 'الكل') return 'All';
    return arabicCategory;
  }

  // تحديث نص البحث
  void setChallengeSearchQuery(String query) {
    _challengeSearchQuery = query;
    notifyListeners();
  }

  // تحديث التصنيف المختار
  void setChallengeFilter(String filter) {
    _selectedChallengeFilter = filter;
    notifyListeners();
  }

  void toggleTheme() {
    _themeMode = _themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    notifyListeners();
  }

  void setThemeMode(ThemeMode mode) {
    _themeMode = mode;
    notifyListeners();
  }

  static const _sessionKey = 'currentUser_v1';
  static String _localStateKey(String userId) => 'dawem_local_state_v1_$userId';

  Future<void> _saveUserDemoState() async {
    if (!_apiService.config.isDemo || _user.userId.isEmpty) return;
    final snapshot = _apiService.exportDemoState();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_localStateKey(_user.userId), jsonEncode(snapshot));
    } catch (_) {}
    try {
      await _apiService.saveDemoState(_user.userId, snapshot);
    } on ApiException {
      // Best-effort sync; keep UI responsive if the server is temporarily unreachable.
    }
  }

  Future<Map<String, dynamic>> _loadLocalFallbackState(String userId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_localStateKey(userId));
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    return <String, dynamic>{};
  }

  Future<void> _initializeData() async {
    _setLoading(true);
    _goals = [];
    _activeGoal = null;

    // استرجاع جلسة المستخدم ثم جلب بياناته من قاعدة البيانات أو الكاش المحلي على الجهاز
    final prefs = await SharedPreferences.getInstance();
    final rawSession = prefs.getString(_sessionKey);
    if (rawSession != null && rawSession.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawSession);
        if (decoded is Map) {
          final userId = decoded['userId'] as String? ?? '';
          final storedName = decoded['name'] as String? ?? 'User';
          final storedEmail = decoded['email'] as String? ?? '';
          final cachedAvatar = decoded['avatarBase64'] as String?;
          if (userId.isNotEmpty) {
            if (_apiService.config.isDemo) {
              final localSaved = await _loadLocalFallbackState(userId);
              try {
                final sessionData = await _apiService.fetchDemoSessionData(userId);
                final rawState = sessionData['state'];
                final remoteState = rawState is Map ? Map<String, dynamic>.from(rawState) : <String, dynamic>{};
                final savedState = remoteState.isNotEmpty ? remoteState : localSaved;
                final avatar = (sessionData['avatar_base64'] as String?) ?? cachedAvatar;
                _apiService.switchDemoUser(userId, savedState: savedState);
                _isLoggedIn = true;
                _user = UserModel(userId: userId, name: storedName, email: storedEmail, avatarBase64: avatar);
              } on ApiException catch (e) {
                if (e.statusCode == 404 && localSaved.isEmpty) {
                  await prefs.remove(_sessionKey);
                } else {
                  _apiService.switchDemoUser(userId, savedState: localSaved);
                  _isLoggedIn = true;
                  _user = UserModel(userId: userId, name: storedName, email: storedEmail, avatarBase64: cachedAvatar);
                }
              }
            } else {
              _isLoggedIn = true;
              _user = UserModel(userId: userId, name: storedName, email: storedEmail, avatarBase64: cachedAvatar);
            }
          }
        }
      } catch (_) {}
    }

    if (_isLoggedIn) await _syncFromApi();
    _setLoading(false);
  }

  /// Reloads goals, today's tasks, streak/XP, badges and challenges. Each step is independent, so one
  /// failing endpoint does not blank the rest of the screen; the first error is kept in [lastError].
  Future<void> refresh() async {
    await _syncFromApi();
    notifyListeners();
  }

  Future<void> _syncFromApi() async {
    String? firstError;
    Future<void> step(Future<void> Function() run) async {
      try {
        await run();
      } on ApiException catch (e) {
        firstError ??= e.message;
      }
    }

    await step(() => _apiService.ensureProfile(displayName: _user.name));
    await step(() async {
      final goals = await _apiService.getGoals();
      final today = await _apiService.getTodayTasks();
      for (final task in today) {
        for (final goal in goals) {
          if (goal.goalId == task.goalId && !goal.tasks.any((t) => t.taskId == task.taskId)) {
            goal.tasks.add(task);
          }
        }
      }
      for (final goal in goals) {
        if (goal.tasks.isNotEmpty) goal.recomputeCompletedDays();
      }
      _goals = goals;
      final activeId = _activeGoal?.goalId;
      _activeGoal = goals.isEmpty
          ? null
          : goals.firstWhere((g) => g.goalId == activeId, orElse: () => goals.first);
    });
    await step(() async {
      final progress = await _apiService.getProgress();
      _currentStreak = progress.currentStreak;
      _longestStreak = progress.longestStreak;
      _totalXP = progress.totalXp;
    });
    await step(() async => _badges = await _apiService.getBadges());
    await step(() async => _challenges = await _apiService.getChallenges());
    _lastError = firstError;
  }

  void _setLoading(bool value) {
    _isLoading = value;
    notifyListeners();
  }

  /// Sign In with Email & Password (التحقق من الحساب وكلمة المرور من قاعدة البيانات)
  Future<bool> login(String email, String password) async {
    _setLoading(true);
    try {
      final result = await _apiService.demoLogin(email: email.trim(), password: password);
      final userId = result['user_id'] as String? ?? '';
      final userName = result['name'] as String? ?? email.trim().split('@').first.capitalize();
      final storedEmail = result['email'] as String? ?? email.trim();
      final avatarBase64 = result['avatar_base64'] as String?;
      final rawState = result['state'];
      final savedState = rawState is Map ? Map<String, dynamic>.from(rawState) : <String, dynamic>{};

      _user = UserModel(
        userId: userId,
        name: userName,
        email: storedEmail,
        avatarBase64: avatarBase64,
      );
      _isLoggedIn = true;

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _sessionKey,
        jsonEncode({
          'userId': userId,
          'name': userName,
          'email': storedEmail,
          if (avatarBase64 != null) 'avatarBase64': avatarBase64,
        }),
      );

      _apiService.switchDemoUser(userId, savedState: savedState);
      _notifications = [];
      _pendingWelcomeNotification = false;
      await _syncFromApi();
      return true;
    } finally {
      _setLoading(false);
    }
  }

  /// Sign Up / Register (حفظ الحساب الجديد في قاعدة البيانات)
  Future<bool> register(
    String name,
    String email,
    String password, {
    String? avatarBase64,
  }) async {
    _setLoading(true);
    try {
      final cleanName = name.trim();
      final cleanEmail = email.trim();
      final result = await _apiService.demoRegister(
        name: cleanName,
        email: cleanEmail,
        password: password,
        avatarBase64: avatarBase64,
      );
      final userId = result['user_id'] as String? ?? '';
      final savedName = result['name'] as String? ?? cleanName;
      final savedEmail = result['email'] as String? ?? cleanEmail;
      final savedAvatar = (result['avatar_base64'] as String?) ?? avatarBase64;

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _sessionKey,
        jsonEncode({
          'userId': userId,
          'name': savedName,
          'email': savedEmail,
          if (savedAvatar != null) 'avatarBase64': savedAvatar,
        }),
      );

      _user = UserModel(
        userId: userId,
        name: savedName,
        email: savedEmail,
        avatarBase64: savedAvatar,
      );
      _isLoggedIn = true;
      _goals = [];
      _activeGoal = null;
      _currentStreak = 0;
      _longestStreak = 0;
      _totalXP = 0;
      _badges = [];
      _challenges = [];
      _notifications = [
        {
          'id': 'welcome-${DateTime.now().millisecondsSinceEpoch}',
          'type': 'welcome',
          'name': savedName,
          'read': false,
          'createdAt': DateTime.now().toIso8601String(),
        },
      ];
      _pendingWelcomeNotification = true;

      _apiService.switchDemoUser(userId);
      await _syncFromApi();
      await _saveUserDemoState();
      return true;
    } finally {
      _setLoading(false);
    }
  }

  /// Update the logged-in user's profile photo and save it in SQLite.
  Future<void> updateProfilePhoto(Uint8List bytes) async {
    if (bytes.length > 1800000) {
      throw Exception(_currentLanguage == 'Arabic'
          ? 'حجم الصورة كبير جداً (الحد الأقصى 1.8 ميجابايت).'
          : 'Image is too large (max 1.8 MB).');
    }
    final encoded = base64Encode(bytes);
    if (_apiService.config.isDemo && _user.userId.isNotEmpty) {
      await _apiService.updateDemoAvatar(_user.userId, encoded);
    }
    _user = _user.copyWith(avatarBase64: encoded);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _sessionKey,
      jsonEncode({
        'userId': _user.userId,
        'name': _user.name,
        'email': _user.email,
        'avatarBase64': encoded,
      }),
    );
    notifyListeners();
  }

  /// Logout (keeps saved accounts and each account's database records intact)
  Future<void> logout() async {
    await _saveUserDemoState();

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_sessionKey);
    await prefs.remove('currentUserEmail');
    await prefs.remove('isLoggedIn');

    _apiService.switchDemoUser(null);
    _isLoggedIn = false;
    _user = UserModel(userId: '', name: '', email: '');
    _goals = [];
    _activeGoal = null;
    _currentStreak = 0;
    _longestStreak = 0;
    _totalXP = 0;
    _challenges = [];
    _badges = [];
    _notifications = [];
    _pendingWelcomeNotification = false;

    notifyListeners();
  }

  /// Completes a daily task. XP and streak come from the backend response (it is authoritative and
  /// idempotent); a completion cannot be undone. Returns an error message, or null on success.
  Future<String?> toggleTask(String taskId) async {
    GoalModel? goal;
    DailyTaskModel? task;
    for (final g in _goals) {
      for (final t in g.tasks) {
        if (t.taskId == taskId) {
          goal = g;
          task = t;
        }
      }
    }
    if (goal == null || task == null || task.isCompleted) return null;

    final isArabic = _currentLanguage == 'Arabic';
    final lockError = taskLockReason(task);
    if (lockError != null) return lockError;

    final isDemo = _apiService.config.isDemo;
    if (!isDemo) {
      task.isCompleted = true; // optimistic for remote backend; reverted on refusal
      notifyListeners();
    }
    try {
      final result = await _apiService.completeTask(taskId: taskId, goalId: goal.goalId);
      task.isCompleted = true;
      _totalXP = result.totalXp;
      _currentStreak = result.currentStreak;
      if (result.longestStreak > _longestStreak) _longestStreak = result.longestStreak;
      goal.recomputeCompletedDays();
      _lastError = null;
      playSuccessSound();
      triggerHaptic();
      try {
        _badges = await _apiService.getBadges(); // the stream consumer may have awarded one
      } on ApiException {
        // Badges refresh on the next sync.
      }
      await _saveUserDemoState();
      notifyListeners();
      return null;
    } on ApiException catch (e) {
      task.isCompleted = false;
      final msg = e.code == 'previous_incomplete'
          ? (isArabic
              ? 'يجب إنهاء الموضوع أو الاختبار السابق أولاً.'
              : 'Finish the previous topic or quiz first.')
          : e.code == 'daily_limit'
              ? (isArabic
                  ? 'أتممت موضوع واختبار اليوم بالفعل! يُفتح التالي بعد الساعة 12 منتصف الليل.'
                  : 'You already completed today\'s session! Come back after midnight.')
              : e.code == 'future_task'
                  ? (isArabic
                      ? 'هذا اليوم لم يبدأ بعد، يمكنك إتمام مهام اليوم الحالي فقط.'
                      : 'This day has not started yet. You can only complete today\'s session.')
                  : e.message;
      _lastError = msg;
      notifyListeners();
      return msg;
    }
  }

  /// Create a new Goal. When a study file is attached it is indexed first (dawem-ai), so the AI plan
  /// can be generated from it right away; if indexing fails nothing is created.
  Future<GoalModel> createGoal({
    required String title,
    required int durationDays,
    required int dailyMinutes,
    String? learningFile,
    Uint8List? learningFileBytes,
  }) async {
    _setLoading(true);
    try {
      String? fileId;
      if (learningFile != null) {
        if (learningFileBytes == null || learningFileBytes.isEmpty) {
          throw const ApiException(statusCode: -1, code: 'file_unreadable', message: 'The selected file could not be read.');
        }
        fileId = 'f-${DateTime.now().microsecondsSinceEpoch}';
        await _apiService.indexFile(fileId: fileId, fileName: learningFile, bytes: learningFileBytes);
      }
      final newGoal = await _apiService.createGoal(
        title: title,
        durationDays: durationDays,
        dailyMinutes: dailyMinutes,
        learningFile: learningFile,
      );
      if (fileId != null) newGoal.learningFileIds = [fileId];
      _goals.insert(0, newGoal);
      _activeGoal = newGoal;
      await _saveUserDemoState();
      return newGoal;
    } finally {
      _setLoading(false);
    }
  }

  /// Index pasted notes so they can be used for plans and quizzes. Returns the new file id.
  Future<String> addNotes({required String fileName, required String text}) async {
    final fileId = 'n-${DateTime.now().microsecondsSinceEpoch}';
    await _apiService.indexNotes(fileId: fileId, fileName: fileName, text: text);
    await _saveUserDemoState();
    return fileId;
  }

  /// Delete a Goal by ID and clear active goal if deleted (the backend has no goal-delete endpoint
  /// yet, so this only removes it from the app until the next sync).
  void deleteGoal(String goalId) {
    final removed = _goals.where((g) => g.goalId == goalId).toList();
    _apiService.deleteDemoGoal(goalId);
    _goals.removeWhere((goal) => goal.goalId == goalId);
    if (_activeGoal?.goalId == goalId) {
      _activeGoal = _goals.isNotEmpty ? _goals.first : null;
    }
    final stillUsed = _goals.expand((g) => g.learningFileIds).toSet();
    for (final g in removed) {
      for (final fid in g.learningFileIds) {
        if (!stillUsed.contains(fid)) {
          _apiService.deleteFile(fid).catchError((_) {});
        }
      }
    }
    _saveUserDemoState();
    notifyListeners();
  }

  /// Attaches and indexes a study file specifically for [goalId].
  Future<void> attachFileToGoal({
    required String goalId,
    required String fileName,
    required Uint8List bytes,
  }) async {
    if (bytes.isEmpty) {
      throw const ApiException(
        statusCode: -1,
        code: 'file_unreadable',
        message: 'The selected file could not be read.',
      );
    }
    final goal = _goals.firstWhere((g) => g.goalId == goalId);
    _setLoading(true);
    try {
      final fileId = 'f-${DateTime.now().microsecondsSinceEpoch}';
      await _apiService.indexFile(fileId: fileId, fileName: fileName, bytes: bytes);
      goal.learningFileIds = [fileId];
      goal.attachedPdf = fileName;
      await _saveUserDemoState();
      notifyListeners();
    } finally {
      _setLoading(false);
    }
  }

  /// Select active goal
  void selectGoal(GoalModel goal) {
    _activeGoal = goal;
    notifyListeners();
  }

  /// Generates a plan for [goalId]: grounded in its attached files when present,
  /// or an AI-suggested curriculum from the goal title when no file is attached.
  Future<void> generateAiPlan(String goalId) async {
    final goal = _goals.firstWhere((g) => g.goalId == goalId);
    _setLoading(true);
    try {
      final fileIds = List<String>.of(goal.learningFileIds);
      final plan = await _apiService.generatePlan(goal: goal, fileIds: fileIds);
      goal.tasks = plan.tasks;
      goal.planId = plan.planId;
      goal.status = 'PLAN_READY';
      goal.learningFileIds = fileIds;
      goal.recomputeCompletedDays();
      await _saveUserDemoState();
    } finally {
      _setLoading(false);
    }
  }

  /// Generates a quiz from indexed files (answers are only revealed by [submitQuiz] in backend mode).
  Future<QuizModel> generateQuiz({required List<String> fileIds, String? topic, int? numMcqs, int? numRecall}) =>
      _apiService.generateQuiz(fileIds: fileIds, topic: topic, numMcqs: numMcqs, numRecall: numRecall);

  Future<QuizModel> generateQuizForGoal(
    GoalModel goal, {
    String? topic,
    int? numMcqs,
    int? numRecall,
  }) async {
    final fileIds = List<String>.of(goal.learningFileIds);
    final effectiveTopic = (topic != null && topic.trim().isNotEmpty)
        ? (fileIds.isEmpty ? '${goal.title} - ${topic.trim()}' : topic.trim())
        : goal.title;
    return _apiService.generateQuiz(
      fileIds: fileIds,
      topic: effectiveTopic,
      numMcqs: numMcqs,
      numRecall: numRecall,
    );
  }

  Future<QuizResultModel> submitQuiz(
    QuizModel quiz,
    Map<String, int> answers, {
    Map<String, String> recallAnswers = const {},
  }) =>
      _apiService.submitQuiz(quiz, answers, recallAnswers: recallAnswers);

  /// Join a challenge. Returns an error message, or null on success.
  Future<String?> joinChallenge(String challengeId) async {
    try {
      await _apiService.joinChallenge(challengeId);
      for (final c in _challenges) {
        if (c.challengeId == challengeId) c.isJoined = true;
      }
      _lastError = null;
      await _saveUserDemoState();
      notifyListeners();
      return null;
    } on ApiException catch (e) {
      _lastError = e.message;
      notifyListeners();
      return e.message;
    }
  }

  /// Creates a challenge the user joins automatically. Returns an error message, or null on success.
  Future<String?> createChallenge({
    required String title,
    required String goalType,
    required int rewardXp,
    required int daysLeft,
  }) async {
    try {
      final challenge = await _apiService.createChallenge(
        title: title,
        goalType: goalType,
        rewardXp: rewardXp,
        daysLeft: daysLeft,
      );
      _challenges.insert(0, challenge);
      _lastError = null;
      await _saveUserDemoState();
      notifyListeners();
      return null;
    } on ApiException catch (e) {
      _lastError = e.message;
      notifyListeners();
      return e.message;
    }
  }

  // متغيرات حالة الإشعارات صريحة لتجنب أي مشاكل في التحديث
  bool _notifReminders = true;
  bool _notifAchievements = true;
  bool _notifChallenges = true;

  bool get notifReminders => _notifReminders;
  bool get notifAchievements => _notifAchievements;
  bool get notifChallenges => _notifChallenges;

  void updateNotificationSetting(String key, bool value) {
    if (key == 'reminders') _notifReminders = value;
    if (key == 'achievements') _notifAchievements = value;
    if (key == 'challenges') _notifChallenges = value;
    notifyListeners(); 
  }

  /// Update notification preferences
  void updateNotificationPref(String key, bool value) {
    _user.notificationPreferences[key] = value;
    notifyListeners();
  }

  // متغيرات إعدادات الخصوصية
  bool _privacyPublicProfile = true;
  bool _privacyShareActivity = true;
  bool _privacyShowStreak = true;

  bool get privacyPublicProfile => _privacyPublicProfile;
  bool get privacyShareActivity => _privacyShareActivity;
  bool get privacyShowStreak => _privacyShowStreak;

  void updatePrivacySetting(String key, bool value) {
    if (key == 'publicProfile') _privacyPublicProfile = value;
    if (key == 'shareActivity') _privacyShareActivity = value;
    if (key == 'showStreak') _privacyShowStreak = value;
    notifyListeners();
  }
}

extension StringExtension on String {
  String capitalize() {
    if (isEmpty) return this;
    return '${this[0].toUpperCase()}${substring(1)}';
  }
}