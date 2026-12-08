import AppKit
import SwiftUI

struct OverviewView: View {
    private struct LoadKey: Equatable {
        let generation: Int
        let revision: Int
        let day: String
    }

    private struct QuarterlyLoadKey: Equatable {
        let snapshotDate: Date?
        let retry: Int
        let activation: Int
    }

    private enum ViewingScope: Equatable {
        case currentQuarter, quarter(ViewingQuarter), allTime
    }

    @Environment(AccountSession.self) private var account
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = OverviewModel()
    @State private var quarterly = QuarterlyViewingModel()
    @State private var todayDate = Calendar.current.startOfDay(for: .now)
    @State private var days = OverviewDate.scheduleDays()
    @State private var selectedDay: String?
    @State private var scheduleLeadingDay = 7.0
    @State private var scheduleScrollRequest: ScheduleScrollRequest?
    @State private var viewingScope = ViewingScope.currentQuarter
    @State private var showAllQuarterTitles = false
    @State private var quarterlyRetry = 0
    @State private var activation = 0
    let openCollection: (CollectionStatus) -> Void

    private var today: String { OverviewDate.day(todayDate) }
    private var todayIndex: Int { days.firstIndex { $0.id == today } ?? 7 }
    private var visibleDay: String { selectedDay ?? today }
    private var currentQuarter: ViewingQuarter { ViewingQuarter(todayDate) }

    var body: some View {
        Group {
            if account.user == nil && account.busy {
                ProgressView()
            } else if account.user == nil {
                ContentUnavailableView {
                    Label("连接 Bangumi", systemImage: "person.crop.circle")
                } description: {
                    Text("登录后查看放送日程、观看进度和收藏统计。")
                } actions: {
                    SettingsLink { Text("打开账号设置") }.buttonStyle(.borderedProminent)
                }
            } else if let snapshot = model.snapshot {
                dashboard(snapshot)
            } else if let error = model.error, !model.loading {
                LoadFailure(message: error) { Task { await refresh(force: true) } }
            } else {
                ProgressView("正在读取动画收藏…")
            }
        }
        .navigationTitle("追番看板")
        .toolbar {
            if account.user != nil {
                Button { Task { await refresh(force: true) } } label: {
                    Label("刷新追番看板", systemImage: "arrow.clockwise")
                }
                .disabled(model.loading)
            }
        }
        .task(id: LoadKey(generation: account.generation, revision: account.collectionRevision, day: today)) {
            await refresh()
        }
        .task(id: QuarterlyLoadKey(snapshotDate: model.snapshot?.dataCheckedAt, retry: quarterlyRetry, activation: activation)) {
            guard let user = account.user, let snapshot = model.snapshot else { return }
            await quarterly.refresh(titles: snapshot.followed ?? [], username: user.username, api: account.api,
                                    edits: account.collectionEdits, resumeIDs: Set(resumeTitles(snapshot).map(\.id)))
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            updateDates()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            activation += 1
            if today != OverviewDate.day() { updateDates() }
            else if !model.loading { Task { await refresh() } }
        }
    }

    private func updateDates() {
        let now = Calendar.current.startOfDay(for: .now)
        todayDate = now
        days = OverviewDate.scheduleDays(from: now)
        if let selectedDay, !days.contains(where: { $0.id == selectedDay }) {
            self.selectedDay = nil
        }
        scheduleLeadingDay = Double(todayIndex)
    }

    private func refresh(force: Bool = false) async {
        await model.refresh(account: account, today: today, days: days.map(\.id), force: force)
    }

    private func dashboard(_ snapshot: OverviewSnapshot) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let error = model.error {
                    Label("\(error) 正在显示上次缓存的收藏。", systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 28) {
                        continueWatching(snapshot).frame(minWidth: 392)
                        schedule(snapshot).frame(width: 324)
                    }
                    VStack(alignment: .leading, spacing: 24) {
                        continueWatching(snapshot)
                        schedule(snapshot)
                    }
                }

                viewingStatistics(snapshot)

                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 28) {
                        preference(snapshot).frame(minWidth: 392)
                        collectionSummary(snapshot).frame(width: 324)
                    }
                    VStack(alignment: .leading, spacing: 24) {
                        preference(snapshot)
                        collectionSummary(snapshot)
                    }
                }
            }
            .frame(maxWidth: 1120)
            .padding(.horizontal, 28)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity)
        }
    }

    private func resumeTitles(_ snapshot: OverviewSnapshot) -> [OverviewSnapshot.Followed] {
        let edits = account.collectionEdits
        let source: [OverviewSnapshot.Followed]
        let readAt: Date
        if snapshot.hasCollectionStatuses {
            source = snapshot.followed ?? []
            readAt = snapshot.dataCheckedAt
        } else {
            source = (model.cachedWatching?.items ?? []).map { .init($0, status: .watching) }
            readAt = model.cachedWatching?.refreshedAt ?? snapshot.dataCheckedAt
        }
        return Array(source.lazy.filter { title in
            let status = edits.confirmedStatus(forSubject: title.id, readAt: readAt) ?? title.status
            return title.hasProgressToResume(watchedEpisodes: resumeCount(title), status: status)
        }.prefix(3))
    }

    private func resumeCount(_ title: OverviewSnapshot.Followed) -> Int {
        DatedEpisodeProgress.resumeCount(for: title, cached: quarterly.progress[title.id],
                                         confirmed: account.collectionEdits.recentProgress(forSubject: title.id))
    }

    private func continueWatching(_ snapshot: OverviewSnapshot) -> some View {
        let titles = resumeTitles(snapshot)
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("继续追番")
                    .font(.system(size: 26, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button { openCollection(.watching) } label: {
                    Label("全部在看", systemImage: "chevron.right")
                        .labelStyle(TrailingIconLabelStyle())
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }

            if titles.isEmpty {
                let message = snapshot.hasCollectionStatuses ? "记录过分集进度的在看作品会显示在这里。" :
                    (model.error == nil ? "正在读取分集进度…" : "暂时无法读取续看进度。")
                Label(message, systemImage: "play.rectangle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 128, alignment: .center)
                    .background(.quaternary.opacity(0.25), in: .rect(cornerRadius: 14))
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3),
                          alignment: .leading, spacing: 14) {
                    ForEach(titles) { title in posterLink(title, watched: resumeCount(title)) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func posterLink(_ title: OverviewSnapshot.Followed, watched: Int) -> some View {
        let name = title.title ?? "Bangumi #\(title.id)"
        let progress = title.episodeCount.map { "已看 \(watched) / \($0) 集" } ?? "已看 \(watched) 集"

        return NavigationLink(value: title.id) {
            VStack(alignment: .leading, spacing: 8) {
                Color.clear.aspectRatio(0.74, contentMode: .fit)
                    .overlay {
                        GeometryReader { geometry in
                            AnimeCover(url: title.cover, width: geometry.size.width,
                                       height: geometry.size.height, cornerRadius: 12)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let total = title.episodeCount {
                            GeometryReader { geometry in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(.white.opacity(0.30))
                                    Capsule().fill(.white)
                                        .frame(width: geometry.size.width * CGFloat(watched) / CGFloat(total))
                                }
                            }
                            .frame(height: 3)
                            .padding(5)
                            .background(.black.opacity(0.62), in: .capsule)
                            .padding(8)
                            .accessibilityHidden(true)
                        }
                    }
                    .accessibilityHidden(true)
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2, reservesSpace: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(progress)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityValue(progress)
    }

    private func schedule(_ snapshot: OverviewSnapshot) -> some View {
        let updates = snapshot.updates
        let titles = updates?.titles(on: visibleDay)
        let date = days.first { $0.id == visibleDay }?.date
        let maxLeadingDay = max(0, days.count - 7)
        let canScrollLeft = scheduleLeadingDay > 0.1
        let canScrollRight = scheduleLeadingDay < Double(maxLeadingDay) - 0.1
        let isDefaultView = visibleDay == today && abs(scheduleLeadingDay - Double(todayIndex)) < 0.25

        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                sectionTitle("放送日程")
                Spacer(minLength: 4)
                if !isDefaultView {
                    Button("今天") {
                        selectedDay = nil
                        scrollSchedule(to: todayIndex)
                    }
                    .buttonStyle(.borderless)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                }
                HStack(spacing: 2) {
                    Button {
                        let target = max(0, Int(floor((scheduleLeadingDay - 0.25) / 7.0)) * 7)
                        scrollSchedule(to: target)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.semibold))
                            .frame(width: 20, height: 20)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(canScrollLeft ? Color.primary : Color.secondary.opacity(0.35))
                    .disabled(!canScrollLeft)
                    .accessibilityLabel("上一周")

                    Button {
                        let target = min(maxLeadingDay, Int(ceil((scheduleLeadingDay + 0.25) / 7.0)) * 7)
                        scrollSchedule(to: target)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .frame(width: 20, height: 20)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(canScrollRight ? Color.primary : Color.secondary.opacity(0.35))
                    .disabled(!canScrollRight)
                    .accessibilityLabel("下一周")
                }
                if let date {
                    Text(date.formatted(.dateTime.month().day().locale(chinese)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            GeometryReader { geometry in
                let spacing: CGFloat = 2
                let viewportWidth = max(geometry.size.width, 0)
                let dayWidth = max(36, (viewportWidth - spacing * 6) / 7)
                let dayStride = dayWidth + spacing
                let contentWidth = CGFloat(days.count) * dayWidth + CGFloat(max(0, days.count - 1)) * spacing
                let contentKey = ScheduleStripContentKey(
                    dayIDs: days.map(\.id),
                    visibleDay: visibleDay,
                    today: today,
                    updatesCheckedAt: updates?.checkedAt,
                    incomplete: updates?.incomplete,
                    counts: days.map { updates?.titles(on: $0.id)?.count },
                    viewportWidth: viewportWidth
                )

                HorizontalScheduleStrip(
                    contentWidth: contentWidth,
                    viewportWidth: viewportWidth,
                    dayStride: dayStride,
                    todayIndex: todayIndex,
                    today: today,
                    contentKey: contentKey,
                    scrollRequest: scheduleScrollRequest,
                    onLeadingDayChange: { leading in
                        if abs(scheduleLeadingDay - leading) > 0.02 {
                            scheduleLeadingDay = leading
                        }
                    }
                ) {
                    HStack(spacing: spacing) {
                        ForEach(days) { day in
                            dateButton(day, count: updates?.titles(on: day.id)?.count)
                                .frame(width: dayWidth, height: 64)
                        }
                    }
                    .frame(width: contentWidth, height: 64, alignment: .leading)
                }
            }
            .frame(height: 64)

            Divider()

            if let titles, !titles.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text(visibleDay == today ? "今日更新" : "当日排期")
                        .font(.callout.weight(.semibold))
                    Spacer()
                    Text("\(titles.count) 部").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(titles) { update in releaseRow(update) }
                }
                if updates?.incomplete == true {
                    Label("部分排期暂未核对。", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                scheduleStatus(titles: titles, hasFollows: snapshot.total > 0, incomplete: updates?.incomplete == true)
                    .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
                if visibleDay == today,
                   let nextDay = days.first(where: { $0.id > today && updates?.titles(on: $0.id)?.isEmpty == false }),
                   let nextShow = updates?.titles(on: nextDay.id)?.first {
                    Divider()
                    Text("最近排期  ·  \(nextDay.date.formatted(.dateTime.month().day().locale(chinese)))")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    releaseRow(nextShow)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.quaternary.opacity(0.42), in: .rect(cornerRadius: 14))
    }

    private func scrollSchedule(to dayIndex: Int, animated: Bool = true) {
        scheduleScrollRequest = ScheduleScrollRequest(id: UUID(), dayIndex: dayIndex, animated: animated)
    }

    @ViewBuilder
    private func scheduleStatus(titles: [OverviewSnapshot.Update]?, hasFollows: Bool, incomplete: Bool) -> some View {
        if hasFollows, model.loading, titles == nil {
            ProgressView("正在核对放送日期…").controlSize(.small)
                .font(.callout).foregroundStyle(.secondary)
        } else {
            let unavailable = hasFollows && (incomplete || titles == nil)
            let title = unavailable ? "排期暂未核对完整" : (hasFollows ?
                (visibleDay == today ? "今天没有更新" : "这天暂无排期") : "还没有收藏")
            let message = hasFollows ? (unavailable ? "稍后可刷新看板重试。" : "点上方日期查看其他日子的放送。") :
                "收藏动画后会在这里显示排期。"
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: unavailable ? "exclamationmark.circle" : "calendar")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.callout.weight(.semibold))
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private let chinese = Locale(identifier: "zh_CN")

    private func dateButton(_ day: OverviewDate, count: Int?) -> some View {
        let selected = day.id == visibleDay
        let isToday = day.id == today
        let weekday = isToday ? "今天" : day.date.formatted(.dateTime.weekday(.abbreviated).locale(chinese))
        let dayNumber = Calendar.current.component(.day, from: day.date)

        return Button {
            selectedDay = isToday ? nil : day.id
        } label: {
            VStack(spacing: 4) {
                Text(weekday).font(.caption2.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                Text(dayNumber.formatted()).font(.system(size: 18, weight: .semibold).monospacedDigit())
                Text(count.map { $0 > 0 ? $0.formatted() : "·" } ?? "·")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle((count ?? 0) > 0 ? Color.accentColor : Color.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(selected ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(day.date.formatted(.dateTime.month().day().weekday(.wide).locale(chinese)))
        .accessibilityLabel(day.date.formatted(.dateTime.month().day().weekday(.wide).locale(chinese)))
        .accessibilityValue(count.map { "\($0) 部有排期" } ?? "排期待核对")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func releaseRow(_ update: OverviewSnapshot.Update) -> some View {
        NavigationLink(value: update.id) {
            HStack(spacing: 10) {
                AnimeCover(url: update.cover, width: 36, height: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text(update.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    ForEach(update.episodes) { episode in
                        let number = episode.sort.formatted(.number.grouping(.never))
                        Text(episode.title.isEmpty ? "第 \(number) 集" : "第 \(number) 集 · \(episode.title)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                disclosure
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func viewingStatistics(_ snapshot: OverviewSnapshot) -> some View {
        let titles = snapshot.followed ?? []
        let quarter = switch viewingScope {
        case .currentQuarter, .allTime: currentQuarter
        case .quarter(let quarter): quarter
        }
        let selection = switch viewingScope {
        case .currentQuarter: "本季度 · \(quarter.label)"
        case .quarter: quarter.label
        case .allTime: "全部时间"
        }

        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                sectionTitle("观看统计")
                Spacer()
                Menu(selection) {
                    Button("本季度 · \(currentQuarter.label)") { selectViewingScope(.currentQuarter) }
                    ForEach(viewingYears(titles), id: \.self) { year in
                        Menu(String(year) + " 年") {
                            ForEach(Array((1...4).reversed()), id: \.self) { number in
                                let option = ViewingQuarter(year: year, number: number)
                                if option < currentQuarter {
                                    Button("第 \(number) 季度") { selectViewingScope(.quarter(option)) }
                                }
                            }
                        }
                    }
                    Divider()
                    Button("全部时间") { selectViewingScope(.allTime) }
                }
                .fixedSize()
                .accessibilityLabel("统计时段")
                .accessibilityValue(selection)
            }

            if viewingScope == .allTime {
                allTimeStatistics(snapshot)
            } else {
                quarterlyStatistics(QuarterlyViewingReport(quarter: quarter, titles: titles, progress: quarterly.progress))
            }
        }
    }

    private func selectViewingScope(_ scope: ViewingScope) {
        viewingScope = scope
        showAllQuarterTitles = false
    }

    private func viewingYears(_ titles: [OverviewSnapshot.Followed]) -> [Int] {
        let current = currentQuarter
        let calendar = ViewingQuarter.calendar
        var years: Set<Int> = [current.year]
        for title in titles where title.hasViewingProgress {
            if let date = title.collectionUpdatedAt { years.insert(calendar.component(.year, from: date)) }
            for date in quarterly.progress[title.id]?.dates ?? [] {
                years.insert(calendar.component(.year, from: date))
            }
        }
        return years.filter { $0 < current.year || ($0 == current.year && current.number > 1) }.sorted(by: >)
    }

    private func quarterlyStatistics(_ report: QuarterlyViewingReport) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if quarterly.loading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取分集记录…")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else if quarterly.incomplete {
                HStack {
                    Label("部分分集记录暂未读取。", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                    Button("重试") { quarterlyRetry += 1 }
                }
                .font(.caption)
            }

            if !quarterly.loading || !report.watched.isEmpty {
                HStack(spacing: 0) {
                    metric("有分集记录", value: report.watched.count, unit: "部")
                    metricDivider
                    metric("已标记正片", value: report.episodeCount, unit: "集")
                    metricDivider
                    metric("仅有收藏更新时间", value: report.collectionUpdates.count, unit: "部")
                }
                .padding(.vertical, 16)
                .background(.quaternary.opacity(0.38), in: .rect(cornerRadius: 14))
            }

            if !report.watched.isEmpty {
                quarterlyTitles("本季标记过的动画", entries: report.watched)
            }
            if !report.collectionUpdates.isEmpty {
                quarterlyTitles("本季更新过收藏的动画", entries: report.collectionUpdates,
                                detail: "评分、短评和收藏状态变更也会更新收藏日期。")
            }
            if max(report.watched.count, report.collectionUpdates.count) > 6 {
                Button(showAllQuarterTitles ? "收起列表" : "显示全部作品") { showAllQuarterTitles.toggle() }
            }
            if report.watched.isEmpty && report.collectionUpdates.isEmpty && !quarterly.loading && !quarterly.incomplete {
                Label("这个季度暂无带日期的观看记录。", systemImage: "calendar")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func quarterlyTitles(_ heading: String, entries: [QuarterlyViewingReport.Entry],
                                 detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(heading).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), alignment: .leading)], alignment: .leading, spacing: 8) {
                ForEach(entries.prefix(showAllQuarterTitles ? entries.count : 6)) { entry in
                    NavigationLink(value: entry.id) {
                        HStack(spacing: 10) {
                            AnimeCover(url: entry.title.cover, width: 30, height: 42, cornerRadius: 5)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.title.title ?? "Bangumi #\(entry.id)")
                                    .font(.callout.weight(.medium)).lineLimit(1)
                                HStack(spacing: 8) {
                                    if entry.episodes > 0 { Text("标记 \(entry.episodes) 集") }
                                    Text(entry.date.formatted(.dateTime.month().day().locale(chinese)))
                                }
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            disclosure
                        }
                        .padding(6)
                        .background(.quaternary.opacity(0.25), in: .rect(cornerRadius: 8))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func allTimeStatistics(_ snapshot: OverviewSnapshot) -> some View {
        HStack(spacing: 0) {
            metric("看过", value: snapshot.watched, unit: "部")
            metricDivider
            metric("已标记集数", value: snapshot.watchedEpisodes, unit: "集")
            metricDivider
            metric("追番收藏", value: snapshot.total, unit: "部")
        }
        .padding(.vertical, 16)
        .background(.quaternary.opacity(0.38), in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("观看统计")
    }

    private var metricDivider: some View {
        Divider().frame(height: 34).accessibilityHidden(true)
    }

    private func metric(_ label: String, value: Int, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value.formatted()).font(.system(size: 30, weight: .bold).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.65)
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label)，\(value) \(unit)")
    }

    private func collectionSummary(_ snapshot: OverviewSnapshot) -> some View {
        let counts = snapshot.statusCounts
        return VStack(alignment: .leading, spacing: 8) {
            sectionTitle("收藏状态")
            ForEach(CollectionStatus.allCases) { status in
                Button {
                    openCollection(status)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: status.icon)
                            .foregroundStyle(.secondary)
                            .frame(width: 16)
                            .accessibilityHidden(true)
                        Text(status.title)
                        Spacer()
                        if snapshot.hasCollectionStatuses {
                            Text((counts[status] ?? 0).formatted())
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                        disclosure
                    }
                    .font(.callout)
                    .frame(minHeight: 28)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func preference(_ snapshot: OverviewSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("常看题材")
            if snapshot.themes.isEmpty {
                Text("标记作品或分集后，这里会统计你常看的题材。")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                let leadingCount = snapshot.themes.first?.count ?? 1
                ForEach(snapshot.themes.prefix(8)) { theme in
                    HStack(spacing: 10) {
                        Text(theme.name)
                            .frame(width: 64, alignment: .leading)
                        GeometryReader { geometry in
                            Capsule().fill(Color.accentColor.opacity(0.72))
                                .frame(width: geometry.size.width * CGFloat(theme.count) / CGFloat(leadingCount))
                        }
                            .frame(maxWidth: 240)
                            .frame(height: 4)
                            .accessibilityHidden(true)
                        Text("\(theme.count) 部").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .font(.callout)
                    .accessibilityElement(children: .combine)
                }
                Text("统计自 \(snapshot.themeSampleCount) 部有观看记录的作品")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var disclosure: some View {
        Image(systemName: "chevron.right")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }
}

private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon.font(.caption2.weight(.semibold))
        }
    }
}

private struct ScheduleScrollRequest: Equatable {
    let id: UUID
    let dayIndex: Int
    let animated: Bool
}

private struct ScheduleStripContentKey: Equatable {
    let dayIDs: [String]
    let visibleDay: String
    let today: String
    let updatesCheckedAt: Date?
    let incomplete: Bool?
    let counts: [Int?]
    let viewportWidth: CGFloat
}

private struct HorizontalScheduleStrip<Content: View>: NSViewRepresentable {
    let contentWidth: CGFloat
    let viewportWidth: CGFloat
    let dayStride: CGFloat
    let todayIndex: Int
    let today: String
    let contentKey: ScheduleStripContentKey
    let scrollRequest: ScheduleScrollRequest?
    let onLeadingDayChange: (Double) -> Void
    @ViewBuilder let content: () -> Content

    func makeCoordinator() -> Coordinator {
        Coordinator(onLeadingDayChange: onLeadingDayChange)
    }

    func makeNSView(context: Context) -> HorizontalWheelScrollView {
        let scrollView = HorizontalWheelScrollView()
        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.horizontalScrollElasticity = .allowed
        scrollView.verticalScrollElasticity = .none

        let hostingView = NSHostingView(rootView: content())
        hostingView.sizingOptions = []
        hostingView.frame = CGRect(x: 0, y: 0, width: contentWidth, height: 64)
        scrollView.documentView = hostingView

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.boundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        context.coordinator.hostingView = hostingView
        context.coordinator.lastToday = today
        return scrollView
    }

    func updateNSView(_ scrollView: HorizontalWheelScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onLeadingDayChange = onLeadingDayChange

        guard let hostingView = coordinator.hostingView else { return }
        coordinator.suppressNotifications = true
        defer { coordinator.suppressNotifications = false }

        let previousStride = coordinator.lastDayStride
        let previousWidth = coordinator.lastViewportWidth
        let previousLeading = previousStride > 0 ? scrollView.contentView.bounds.origin.x / previousStride : Double(todayIndex)

        if coordinator.lastContentKey != contentKey {
            hostingView.rootView = content()
            hostingView.frame = CGRect(x: 0, y: 0, width: contentWidth, height: 64)
            coordinator.lastContentKey = contentKey
        }

        coordinator.lastViewportWidth = viewportWidth
        coordinator.lastDayStride = dayStride

        let maxX = max(0, contentWidth - viewportWidth)

        if !coordinator.didSetInitialOffset {
            if viewportWidth > 0 {
                let initialX = min(max(0, CGFloat(todayIndex) * dayStride), maxX)
                scrollView.contentView.scroll(to: NSPoint(x: initialX, y: 0))
                scrollView.reflectScrolledClipView(scrollView.contentView)
                coordinator.didSetInitialOffset = true
            }
        } else if coordinator.lastToday != today {
            coordinator.lastToday = today
            let targetX = min(max(0, CGFloat(todayIndex) * dayStride), maxX)
            scrollView.contentView.scroll(to: NSPoint(x: targetX, y: 0))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            let leading = dayStride > 0 ? Double(targetX / dayStride) : Double(todayIndex)
            Task { @MainActor in onLeadingDayChange(leading) }
        } else if previousWidth != viewportWidth, previousWidth > 0, viewportWidth > 0 {
            let preservedX = min(max(0, CGFloat(previousLeading) * dayStride), maxX)
            scrollView.contentView.scroll(to: NSPoint(x: preservedX, y: 0))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        if let request = scrollRequest, request.id != coordinator.lastScrollRequestID, viewportWidth > 0 {
            coordinator.lastScrollRequestID = request.id
            let targetX = min(max(0, CGFloat(request.dayIndex) * dayStride), maxX)
            let finalLeading = dayStride > 0 ? Double(targetX / dayStride) : Double(request.dayIndex)
            if request.animated {
                NSAnimationContext.runAnimationGroup { animationContext in
                    animationContext.duration = 0.22
                    animationContext.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    scrollView.contentView.animator().setBoundsOrigin(NSPoint(x: targetX, y: 0))
                } completionHandler: {
                    Task { @MainActor in
                        scrollView.reflectScrolledClipView(scrollView.contentView)
                        coordinator.onLeadingDayChange(finalLeading)
                    }
                }
            } else {
                scrollView.contentView.scroll(to: NSPoint(x: targetX, y: 0))
                scrollView.reflectScrolledClipView(scrollView.contentView)
                Task { @MainActor in coordinator.onLeadingDayChange(finalLeading) }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: HorizontalWheelScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? viewportWidth, height: 64)
    }

    @MainActor
    final class Coordinator: NSObject {
        var hostingView: NSHostingView<Content>?
        var didSetInitialOffset = false
        var lastContentKey: ScheduleStripContentKey?
        var lastToday: String?
        var lastScrollRequestID: UUID?
        var lastViewportWidth: CGFloat = 0
        var lastDayStride: CGFloat = 0
        var suppressNotifications = false
        var onLeadingDayChange: (Double) -> Void

        init(onLeadingDayChange: @escaping (Double) -> Void) {
            self.onLeadingDayChange = onLeadingDayChange
        }

        @objc func boundsDidChange(_ notification: Notification) {
            guard !suppressNotifications, lastDayStride > 0,
                  let clipView = notification.object as? NSClipView else { return }
            let leading = max(0, Double(clipView.bounds.origin.x / lastDayStride))
            let callback = onLeadingDayChange
            Task { @MainActor in
                callback(leading)
            }
        }
    }
}

private final class HorizontalWheelScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        let absX = abs(event.scrollingDeltaX)
        let absY = abs(event.scrollingDeltaY)

        if event.modifierFlags.contains(.shift), absY > absX {
            if let horizontal = Self.horizontalScrollEvent(from: event) {
                super.scrollWheel(with: horizontal)
                return
            }
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12
            let maxX = max(0, (documentView?.bounds.width ?? 0) - contentView.bounds.width)
            let nextX = min(max(0, contentView.bounds.origin.x - delta), maxX)
            contentView.scroll(to: NSPoint(x: nextX, y: 0))
            reflectScrolledClipView(contentView)
            return
        }

        if absX > absY, absX > 0 {
            super.scrollWheel(with: event)
            return
        }

        if absY >= absX, absY > 0, !event.modifierFlags.contains(.shift) {
            nextResponder?.scrollWheel(with: event)
            return
        }

        super.scrollWheel(with: event)
    }

    private static func horizontalScrollEvent(from event: NSEvent) -> NSEvent? {
        guard let cg = event.cgEvent?.copy() else { return nil }
        let delta = cg.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let point = cg.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let fixed = cg.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        cg.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 0)
        cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0)
        cg.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: delta)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: point)
        cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: fixed)
        return NSEvent(cgEvent: cg)
    }
}
