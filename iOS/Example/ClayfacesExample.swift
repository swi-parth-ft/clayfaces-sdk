import SwiftUI
import Clayfaces

@main struct ClayfacesExample: App {
    @State private var look: AvatarRecipe
    private static let recipeKey = "clayfaces.demo.recipe"

    init() {
        let restored = AvatarRecipe.decode(UserDefaults.standard.data(forKey: Self.recipeKey)) ?? AvatarRecipe()
        _look = State(initialValue: restored)
        Task { try? await ClayfacesView.preload(appearance: restored) }
    }

    var body: some Scene {
        WindowGroup {
            ClayfacesStudio(look: $look)
                .onChange(of: look) { UserDefaults.standard.set(try? look.encoded(), forKey: Self.recipeKey) }
        }
    }
}

struct ClayfacesStudio: View {
    @Binding var look: AvatarRecipe
    @State private var performance: ClayfacesPerformance?
    @State private var selection = "person_waving"
    @State private var editing = false
    var body: some View {
        NavigationStack {
            VStack {
                ClayfacesView(appearance: look, performance: performance)
                Picker("Performance", selection: $selection) {
                    ForEach(ClayfacesPerformance.actions) { Text($0.name).tag($0.id) }
                }
                Button("Play performance") { performance = ClayfacesPerformance(selection) }
                    .buttonStyle(.borderedProminent)
                Button("Edit character") { editing = true }
            }.padding().navigationTitle("Clayfaces")
        }
        .sheet(isPresented: $editing) { ClayfacesEditor(appearance: $look) }
    }
}
