import SwiftUI

struct OpenSourceLicensesSheet: View {
    @Binding var isPresented: Bool
    @State private var copied = false

    private let licenseNoticeText = """
    PHOTO COMANDOR — OPEN SOURCE LICENSE (MIT)
    Copyright (c) 2026 Henrik Lorenzen

    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.

    ----------------------------------------------------------------------

    THIRD-PARTY OPEN-SOURCE SOFTWARE & DATABASE NOTICES

    1. Lensfun Library (liblensfun)
       Copyright (C) 2007-2026 Andrew Zabolotny and the Lensfun Contributors.
       Licensed under the GNU Lesser General Public License, version 3.0 (LGPL-3.0).
       This application dynamically links to the unmodified Lensfun shared library (liblensfun.dylib).
       Under LGPL-3.0, you are entitled to receive the corresponding source code of Lensfun and to
       relink or replace the shared library in accordance with Section 4 of the GNU LGPL v3.0:
       https://gnu.org  |  https://github.com

    2. Lensfun Camera & Lens Calibration Database
       Copyright (C) Lensfun Database Contributors.
       Licensed under the Creative Commons Attribution-ShareAlike 3.0 Unported License (CC-BY-SA 3.0):
       https://creativecommons.org

    3. OpenCV (Open Source Computer Vision Library: core, imgproc, stitching)
       Copyright (C) 2000-2026, Intel Corporation, Willow Garage Inc., NVIDIA Corporation, and OpenCV Contributors.
       Licensed under the Apache License, Version 2.0:
       https://apache.org
       Unless required by applicable law or agreed to in writing, software distributed under the License
       is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
    """

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Open-Source Licenses & Legal Notices", systemImage: "doc.text.magnifyingglass")
                    .font(.headline)
                    .foregroundColor(.accentColor)
                Spacer()
                Button(action: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(licenseNoticeText, forType: .string)
                    copied = true
                }) {
                    Label(copied ? "Copied" : "Copy All Notices", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .controlSize(.small)
                Button(action: { isPresented = false }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }

            Text("This application incorporates the following third-party open-source components in compliance with their respective licenses:")
                .font(.caption)
                .foregroundColor(.secondary)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    licenseCard(
                        title: "Lensfun Library (liblensfun)",
                        badge: "LGPL-3.0",
                        subtitle: "Copyright © 2007–2026 Andrew Zabolotny & Lensfun Contributors",
                        bodyText: "Dynamically linked via liblensfun.dylib. Pursuant to Section 4 of the GNU Lesser General Public License v3.0, users may inspect, replace, or relink the shared Lensfun library, and obtain the complete corresponding Lensfun source code at https://github.com (see https://gnu.org)."
                    )
                    licenseCard(
                        title: "Lensfun Camera & Lens Profile Database",
                        badge: "CC-BY-SA 3.0",
                        subtitle: "Copyright © Lensfun Database Contributors",
                        bodyText: "Optical distortion, chromatic aberration, and vignetting calibration profiles are licensed under Creative Commons Attribution-ShareAlike 3.0 Unported (https://creativecommons.org)."
                    )
                    licenseCard(
                        title: "OpenCV 5 (core, imgproc, stitching)",
                        badge: "Apache 2.0",
                        subtitle: "Copyright © 2000–2026 Intel Corp., Willow Garage Inc., NVIDIA Corp., & OpenCV Contributors",
                        bodyText: "Licensed under the Apache License, Version 2.0 (https://apache.org). Distributed on an \"AS IS\" BASIS without warranties or conditions of any kind."
                    )
                }
                .padding(.vertical, 2)
            }
            .frame(height: 310)
        }
        .padding(20)
        .frame(width: 560)
    }

    private func licenseCard(title: String, badge: String, subtitle: String, bodyText: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.subheadline.bold())
                Spacer()
                Text(badge)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.18), in: Capsule())
                    .foregroundColor(.accentColor)
            }
            Text(subtitle).font(.caption2).foregroundColor(.secondary)
            Text(bodyText).font(.caption).foregroundColor(.primary.opacity(0.9)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.10), lineWidth: 0.8))
    }
}
