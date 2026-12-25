/// 所行映我（SlowLight）顶层信息架构：今天、计划、专注、回顾、想法（4+1）。
enum HomePrimarySection {
  today,
  plan,
  focus,
  review,
  ideas,
}

/// 归属于主模块下或抽屉快捷入口的子视图与工具页。
enum HomeToolSection {
  tasks,
  habits,
  quadrant,
  calendar,
  lists,
  observationTags,
  stats,
  weeklyReview,
  timeDistribution,
  milestones,
}

class HomeNavigationState {
  final HomePrimarySection primary;
  final HomeToolSection? tool;

  const HomeNavigationState({
    this.primary = HomePrimarySection.today,
    this.tool,
  });

  const HomeNavigationState.today()
      : primary = HomePrimarySection.today,
        tool = null;

  const HomeNavigationState.plan()
      : primary = HomePrimarySection.plan,
        tool = null;

  const HomeNavigationState.focus()
      : primary = HomePrimarySection.focus,
        tool = null;

  const HomeNavigationState.review()
      : primary = HomePrimarySection.review,
        tool = null;

  const HomeNavigationState.ideas()
      : primary = HomePrimarySection.ideas,
        tool = null;

  bool get isToday => primary == HomePrimarySection.today && tool == null;
  bool get isPlan => primary == HomePrimarySection.plan && tool == null;
  bool get isFocus => primary == HomePrimarySection.focus && tool == null;
  bool get isReview => primary == HomePrimarySection.review && tool == null;
  bool get isIdeas => primary == HomePrimarySection.ideas && tool == null;
  bool get isTool => tool != null;

  bool get isPlanFamily =>
      isPlan ||
      tool == HomeToolSection.tasks ||
      tool == HomeToolSection.habits ||
      tool == HomeToolSection.quadrant ||
      tool == HomeToolSection.calendar;

  bool get isReviewFamily =>
      isReview ||
      tool == HomeToolSection.milestones ||
      tool == HomeToolSection.stats ||
      tool == HomeToolSection.weeklyReview ||
      tool == HomeToolSection.timeDistribution;

  /// Android 底部 5 位导航栏（今天 · 计划 · ＋ · 回顾 · 想法）在计划/回顾及其常用子视图下保持常驻。
  bool get isPinnedTabTool =>
      tool == HomeToolSection.tasks ||
      tool == HomeToolSection.habits ||
      tool == HomeToolSection.quadrant ||
      tool == HomeToolSection.calendar ||
      tool == HomeToolSection.milestones ||
      tool == HomeToolSection.stats;

  bool get showsMobileBottomBar =>
      (tool == null && primary != HomePrimarySection.focus) || isPinnedTabTool;

  HomeNavigationState openPrimary(HomePrimarySection value) =>
      HomeNavigationState(primary: value);

  HomeNavigationState openTool(HomeToolSection value) {
    final owner = switch (value) {
      HomeToolSection.tasks ||
      HomeToolSection.habits ||
      HomeToolSection.quadrant ||
      HomeToolSection.calendar =>
        HomePrimarySection.plan,
      HomeToolSection.milestones ||
      HomeToolSection.stats ||
      HomeToolSection.weeklyReview ||
      HomeToolSection.timeDistribution =>
        HomePrimarySection.review,
      HomeToolSection.lists || HomeToolSection.observationTags => primary,
    };
    return HomeNavigationState(primary: owner, tool: value);
  }

  HomeNavigationState closeTool() => HomeNavigationState(primary: primary);

  String get title {
    if (tool != null) {
      return switch (tool!) {
        HomeToolSection.tasks => '任务',
        HomeToolSection.habits => '习惯',
        HomeToolSection.quadrant => '四象限',
        HomeToolSection.calendar => '日历',
        HomeToolSection.lists => '清单',
        HomeToolSection.observationTags => '标签',
        HomeToolSection.stats => '数一数',
        HomeToolSection.weeklyReview => '每周回顾',
        HomeToolSection.timeDistribution => '时间分配',
        HomeToolSection.milestones => '大事记',
      };
    }
    return switch (primary) {
      HomePrimarySection.today => '今天',
      HomePrimarySection.plan => '计划',
      HomePrimarySection.focus => '专注',
      HomePrimarySection.review => '回顾',
      HomePrimarySection.ideas => '想法',
    };
  }
}
