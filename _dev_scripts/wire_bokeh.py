p = "/Users/henrik/ApertureStudio/ApertureEngine.swift"
s = open(p).read()

s = s.replace(
    "    var portraitDisparityCI: CIImage? = nil\n",
    "    nonisolated(unsafe) var portraitDisparityCI: CIImage? = nil\n"
)

old_gpu = """    nonisolated func applyFastGPUStages(to input: CIImage, recipe: EditRecipe, overlayMaskID: UUID? = nil) -> CIImage {
        var current = input"""

new_gpu = """    nonisolated func applyFastGPUStages(to input: CIImage, recipe: EditRecipe, overlayMaskID: UUID? = nil) -> CIImage {
        var current = input

        // 2b. Portrait Depth Bokeh (iPhone auxiliary disparity map)
        if recipe.portraitBokehAmount > 0.005, let disp = portraitDisparityCI, disp.extent.width > 1, disp.extent.height > 1 {
            let sx = current.extent.width / disp.extent.width
            let sy = current.extent.height / disp.extent.height
            let scaledDisp = disp.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            let inv = CIFilter.colorInvert()
            inv.inputImage = scaledDisp
            if let bgMask = inv.outputImage?.cropped(to: current.extent),
               let blur = CIFilter(name: "CIMaskedVariableBlur") {
                blur.setValue(current.clampedToExtent(), forKey: kCIInputImageKey)
                blur.setValue(bgMask, forKey: "inputMask")
                blur.setValue(recipe.portraitBokehAmount * 28.0, forKey: kCIInputRadiusKey)
                if let out = blur.outputImage?.cropped(to: current.extent) {
                    current = out
                }
            }
        }"""

assert old_gpu in s, "Kunne ikke finde applyFastGPUStages"
s = s.replace(old_gpu, new_gpu, 1)
open(p, "w").write(s)
print("Portrait Depth Bokeh GPU-filter koblet ind!")
