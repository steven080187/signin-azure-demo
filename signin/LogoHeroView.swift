//
//  LogoHeroView.swift
//  signin
//

import SwiftUI

struct LogoHeroView: View {
    var body: some View {
        Image("NCADDLogo")
            .resizable()
            .scaledToFit()
            .accessibilityLabel("NCADD logo")
    }
}
