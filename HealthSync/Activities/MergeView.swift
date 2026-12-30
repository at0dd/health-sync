import Core
import SwiftUI

/// Choosing which copy supplies each part of a Merge (docs/adr/0005). Every copy is loaded so only
/// copies that really have a part are offered for it; choices start from the Merge Priority.
struct MergeView: View {
    @State var request: MergeRequest
    let confirmTitle: String
    let onConfirm: (MergeRequest) async throws -> Void
    @Environment(ActivitiesModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(AppRouter.self) private var router
    @State private var data: [ActivityRecord.ID: RecordData] = [:]
    @State private var failures: [ActivityRecord.ID: String] = [:]
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var saveError: String?

    var body: some View {
        List {
            Section {
                ForEach(request.candidates) { record in
                    HStack(spacing: 10) {
                        Circle().fill(color(record)).frame(width: 10, height: 10)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(RecordStyle.label(record))
                            Text(details(record))
                                .font(.caption)
                                .foregroundStyle(failures[record.id] == nil ? .secondary : Color.orange)
                        }
                        Spacer()
                        if isLoading && data[record.id] == nil && failures[record.id] == nil { ProgressView() }
                    }
                }
            } header: {
                Text("Copies")
            } footer: {
                Text("Merging saves one new workout to Apple Health, taking each part whole from one copy.")
            }

            Section {
                ForEach(MergePart.allCases, id: \.self) { part in
                    let options = request.candidates.filter { data[$0.id]?.has(part) ?? false }
                    if options.isEmpty {
                        LabeledContent(part.displayName, value: isLoading ? "Loading…" : "No copy has this")
                    } else {
                        Picker(part.displayName, selection: choice(for: part)) {
                            ForEach(options) { record in
                                Text(optionLabel(record, part)).tag(record.id)
                            }
                        }
                    }
                }
            } header: {
                Text("Take Each Part From")
            } footer: {
                Text("Defaults follow Settings › Merge Priority.")
            }

            Section {
                if !request.ownWorkoutsToDelete.isEmpty {
                    Label("HealthSync deletes its earlier copy.", systemImage: "trash")
                }
                if !request.replacedWorkouts.isEmpty {
                    Label("Delete \(copies(of: request.replacedWorkouts.map(\.source.name))) yourself in the Health app. Apple doesn't let apps delete other apps' workouts, so they go on the Cleanup Checklist in Transfers.",
                          systemImage: "checklist")
                }
            } header: {
                Text("Afterwards")
            }
            .font(.subheadline)
        }
        .navigationTitle("Merge")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if confirmTitle == "Merge" {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                Task { await confirm() }
            } label: {
                Group {
                    if isSaving { ProgressView() } else { Text(confirmTitle) }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .disabled(isLoading || isSaving || data.isEmpty)
            .padding()
        }
        .task { await load() }
        .alert("Couldn't Merge", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
        #if DEBUG
        // `-AutoMerge YES` (with `-OpenMerge YES`) merges as soon as the copies load, then shows Transfers.
        .onChange(of: isLoading) {
            guard !isLoading, UserDefaults.standard.bool(forKey: "AutoMerge") else { return }
            Task {
                await confirm()
                try? await Task.sleep(for: .seconds(4))
                router.selectedTab = .transfers
            }
        }
        #endif
    }

    private func color(_ record: ActivityRecord) -> Color { RecordStyle.color(record, among: request.records) }

    private func has(_ record: ActivityRecord, _ part: MergePart) -> Bool { data[record.id]?.has(part) ?? false }

    private func choice(for part: MergePart) -> Binding<ActivityRecord.ID> {
        Binding(
            get: { request.source(for: part, has: has)?.id ?? "" },
            set: { request.choices[part] = $0 }
        )
    }

    private func details(_ record: ActivityRecord) -> String {
        if let failure = failures[record.id] { return failure }
        let summary = record.summary
        var parts = [summary.start.formatted(date: .omitted, time: .shortened), Format.duration(summary.activeDuration)]
        if let meters = summary.distanceMeters, meters > 0 { parts.append(Format.distance(meters: meters, units: model.units)) }
        return parts.joined(separator: " · ")
    }

    /// "Garmin · avg 142 bpm", or "Garmin · 1:12:17 · 58.5 km" for times and totals.
    private func optionLabel(_ record: ActivityRecord, _ part: MergePart) -> String {
        let label = RecordStyle.label(record)
        guard let loaded = data[record.id] else { return label }
        switch part {
        case .totals:
            var text = "\(label) · \(Format.duration(loaded.summary.activeDuration))"
            if let meters = loaded.summary.distanceMeters, meters > 0 { text += " · " + Format.distance(meters: meters, units: model.units) }
            return text
        case .route:
            return label
        default:
            guard let kind = part.measurementKind,
                  let average = loaded.measurements.first(where: { $0.kind == kind })?.average else { return label }
            return "\(label) · avg \(Format.value(average, kind: kind, activity: loaded.summary.kind, units: model.units))"
        }
    }

    private func load() async {
        isLoading = true
        await withTaskGroup(of: (ActivityRecord.ID, Result<RecordData, Error>).self) { group in
            for record in request.candidates where data[record.id] == nil {
                group.addTask {
                    do { return (record.id, .success(try await model.recordData(record))) }
                    catch { return (record.id, .failure(error)) }
                }
            }
            for await (id, result) in group {
                switch result {
                case .success(let loaded): data[id] = loaded
                case .failure(let error): failures[id] = error.localizedDescription
                }
            }
        }
        // Settle each part on a copy that really has it, so the saved request matches what's shown.
        for part in MergePart.allCases {
            request.choices[part] = request.source(for: part, has: has)?.id
        }
        isLoading = false
    }

    private func confirm() async {
        isSaving = true
        defer { isSaving = false }
        do {
            try await onConfirm(request)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}
