#import "PanoramaBridge.h"
#import <dispatch/dispatch.h>
#import <opencv2/opencv.hpp>
#import <opencv2/stitching.hpp>
#import <opencv2/features2d.hpp>
#import <opencv2/stitching/warpers.hpp>
#import <opencv2/stitching/detail/matchers.hpp>
#import <opencv2/stitching/detail/blenders.hpp>
#import <opencv2/stitching/detail/seam_finders.hpp>
#import <opencv2/stitching/detail/exposure_compensate.hpp>
#import <opencv2/stitching/detail/motion_estimators.hpp>

using namespace cv;
using namespace std;

static void releaseMatCallback(void *info, const void *data, size_t size) {
    delete static_cast<cv::Mat *>(info);
}

static cv::Rect findLargestInteriorRectFromMask(const Mat& validMask) {
    Mat mask;
    erode(validMask, mask, getStructuringElement(MORPH_RECT, cv::Size(17, 17)));
    int rows = mask.rows, cols = mask.cols;
    vector<int> heights(cols, 0), st;
    st.reserve(cols + 1);
    int bestArea = 0;
    cv::Rect bestRect(0, 0, cols, rows);
    for (int r = 0; r < rows; r++) {
        const uchar* rowPtr = mask.ptr<uchar>(r);
        for (int c = 0; c < cols; c++) heights[c] = (rowPtr[c] > 0) ? (heights[c] + 1) : 0;
        st.clear();
        for (int c = 0; c <= cols; c++) {
            int h = (c == cols) ? 0 : heights[c];
            while (!st.empty() && h < heights[st.back()]) {
                int height = heights[st.back()];
                st.pop_back();
                int left = st.empty() ? 0 : (st.back() + 1);
                int area = height * (c - left);
                if (area > bestArea) { bestArea = area; bestRect = cv::Rect(left, r - height + 1, c - left, height); }
            }
            st.push_back(c);
        }
    }
    return bestRect;
}

static cv::Ptr<cv::Stitcher> buildFastStitcher(NSInteger mode, BOOL levelExposure, BOOL isPreview, double matchConf, int numFeatures) {
    cv::Ptr<cv::Stitcher> stitcher = Stitcher::create(Stitcher::PANORAMA);
    stitcher->setFeaturesFinder(cv::SIFT::create(numFeatures, 3, 0.03, 12, 1.6));
    stitcher->setFeaturesMatcher(cv::makePtr<detail::BestOf2NearestMatcher>(false, (float)matchConf));
    stitcher->setBundleAdjuster(cv::makePtr<detail::BundleAdjusterRay>());
    stitcher->setWaveCorrection(false);
    stitcher->setWaveCorrectKind(detail::WAVE_CORRECT_HORIZ);
    stitcher->setRegistrationResol(isPreview ? 0.65 : 0.80);
    stitcher->setSeamEstimationResol(0.12);
    stitcher->setCompositingResol(isPreview ? 0.8 : 6.0);
    stitcher->setPanoConfidenceThresh(0.45);
    stitcher->setInterpolationFlags(isPreview ? INTER_LINEAR : INTER_CUBIC);
    stitcher->setSeamFinder(cv::makePtr<detail::DpSeamFinder>(detail::DpSeamFinder::COLOR_GRAD));
    stitcher->setBlender(cv::makePtr<detail::MultiBandBlender>(false, isPreview ? 3 : 5, CV_32F));
    if (mode == 0) stitcher->setWarper(cv::makePtr<SphericalWarper>());
    else if (mode == 1) stitcher->setWarper(cv::makePtr<PlaneWarper>());
    else stitcher->setWarper(cv::makePtr<SphericalWarper>());
    if (levelExposure) stitcher->setExposureCompensator(cv::makePtr<detail::GainCompensator>(1));
    else stitcher->setExposureCompensator(cv::makePtr<detail::NoExposureCompensator>());
    return stitcher;
}
@implementation PanoramaBridge
+ (nullable CGImageRef)stitchCGImages:(NSArray *)cgImages projectionMode:(NSInteger)mode levelExposure:(BOOL)levelExposure autoCrop:(BOOL)autoCrop progress:(nullable void (^)(double progress, NSString *stage))progressHandler {
    void (^report)(double, NSString *) = ^(double pct, NSString *msg) { if (progressHandler) progressHandler(pct, msg); };
    cv::setNumThreads(-1);
    NSUInteger count = cgImages.count;
    if (count < 2) return nil;
    report(0.45, @"Preparing frame buffers...");
    CGImageRef firstCG = (__bridge CGImageRef)cgImages[0];
    CGColorSpaceRef srcCS = CGImageGetColorSpace(firstCG);
    CGColorSpaceRef workingCS = (srcCS && CGColorSpaceGetModel(srcCS) == kCGColorSpaceModelRGB) ? CGColorSpaceRetain(srcCS) : CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
    BOOL isPreview = (MAX(CGImageGetWidth(firstCG), CGImageGetHeight(firstCG)) <= 2200);
    vector<Mat> decoded8(count);
    Mat *decoded8Ptr = decoded8.data();
    dispatch_apply(count, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t idx) {
      try {
        CGImageRef cg = (__bridge CGImageRef)cgImages[idx];
        size_t w = CGImageGetWidth(cg), h = CGImageGetHeight(cg);
        if (w < 32 || h < 32) return;
        Mat rgba8((int)h, (int)w, CV_8UC4);
        CGContextRef ctx = CGBitmapContextCreate(rgba8.data, w, h, 8, rgba8.step, workingCS, (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
        if (!ctx) return;
        CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), cg);
        CGContextRelease(ctx);
        Mat bgr8;
        cvtColor(rgba8, bgr8, COLOR_RGBA2BGR);
        decoded8Ptr[idx] = std::move(bgr8);
      } catch (...) {}
    });
    vector<Mat> imgs8;
    for (size_t i = 0; i < count; i++) if (!decoded8[i].empty()) imgs8.push_back(std::move(decoded8[i]));
    if (imgs8.size() < 2) { CGColorSpaceRelease(workingCS); return nil; }
    report(0.55, @"Matching features & aligning...");
    Mat pano8out;
    try {
        int baseFeats = isPreview ? 2200 : 3500;
        cv::Ptr<cv::Stitcher> stitcher = buildFastStitcher(mode, levelExposure, isPreview, 0.45, baseFeats);
        Stitcher::Status st = stitcher->estimateTransform(imgs8);
        if (st != Stitcher::OK) {
            report(0.62, @"Retrying feature match...");
            stitcher = buildFastStitcher(mode, levelExposure, isPreview, 0.25, baseFeats * 2);
            stitcher->setPanoConfidenceThresh(0.30);
            st = stitcher->estimateTransform(imgs8);
        }
        if (st != Stitcher::OK) {
            vector<int> comp = stitcher->component();
            if (comp.size() >= 2 && comp.size() < imgs8.size()) {
                vector<Mat> sub;
                for (int idx : comp) if (idx >= 0 && idx < (int)imgs8.size()) sub.push_back(imgs8[idx]);
                imgs8 = std::move(sub);
                stitcher = buildFastStitcher(mode, levelExposure, isPreview, 0.25, baseFeats * 2);
                stitcher->setPanoConfidenceThresh(0.30);
                st = stitcher->estimateTransform(imgs8);
            }
        }
        if (st != Stitcher::OK) {
            report(0.0, [NSString stringWithFormat:@"OpenCV align status %d (%lu frames)", (int)st, imgs8.size()]);
            CGColorSpaceRelease(workingCS); return nil;
        }
        report(0.75, @"Warping & blending seams...");
        auto cams = stitcher->cameras();
        auto compIdx = stitcher->component();
        if (cams.size() >= 2 && compIdx.size() == cams.size()) {
            vector<double> focals;
            for (const auto &c : cams) if (std::isfinite(c.focal) && c.focal > 10.0) focals.push_back(c.focal);
            double med = 1000.0;
            if (!focals.empty()) { std::sort(focals.begin(), focals.end()); med = focals[focals.size() / 2]; }
            double scale = isPreview ? std::min(1.0, 1400.0 / std::max(med, 1.0)) : std::min(1.0, 3200.0 / std::max(med, 1.0));
            float warpedFocal = (float)(med * scale);
            cv::Ptr<WarperCreator> wc = (mode == 0) ? cv::Ptr<WarperCreator>(cv::makePtr<cv::CylindricalWarper>()) : ((mode == 1) ? cv::Ptr<WarperCreator>(cv::makePtr<cv::PlaneWarper>()) : cv::Ptr<WarperCreator>(cv::makePtr<cv::SphericalWarper>()));
            cv::Ptr<detail::RotationWarper> warper = wc->create(warpedFocal);
            size_t n = cams.size();
            vector<cv::Point> corners(n); vector<cv::Size> sizes(n); vector<UMat> masks(n), images_warped(n), images_warped_f(n);
            Mat R_ref_inv;
            cams[n / 2].R.convertTo(R_ref_inv, CV_32F);
            R_ref_inv = R_ref_inv.t();
            for (size_t i = 0; i < n; ++i) {
                Mat imgS;
                int origIdx = compIdx[i];
                if (scale < 0.99) resize(imgs8[origIdx], imgS, cv::Size(), scale, scale, INTER_LINEAR);
                else imgS = imgs8[origIdx];
                Mat K = Mat::eye(3, 3, CV_32F); K.at<float>(0,0) = warpedFocal; K.at<float>(1,1) = warpedFocal; K.at<float>(0,2) = imgS.cols * 0.5f; K.at<float>(1,2) = imgS.rows * 0.5f;
                UMat mask(imgS.size(), CV_8U, Scalar::all(255)), maskW;
                Mat Ri; cams[i].R.convertTo(Ri, CV_32F); Ri = R_ref_inv * Ri;
                corners[i] = warper->warp(imgS, K, Ri, INTER_LINEAR, BORDER_REFLECT, images_warped[i]);
                sizes[i] = images_warped[i].size();
                warper->warp(mask, K, Ri, INTER_NEAREST, BORDER_CONSTANT, maskW);
                masks[i] = maskW;
                images_warped[i].convertTo(images_warped_f[i], CV_32F);
            }
            cv::Ptr<detail::SeamFinder> sf = cv::makePtr<detail::DpSeamFinder>(detail::DpSeamFinder::COLOR_GRAD);
            sf->find(images_warped_f, corners, masks);
            cv::Ptr<detail::Blender> blender = cv::makePtr<detail::MultiBandBlender>(false, isPreview ? 3 : 5, CV_32F);
            blender->prepare(corners, sizes);
            for (size_t i = 0; i < n; ++i) {
                Mat iw16s, m8;
                images_warped[i].convertTo(iw16s, CV_16S);
                masks[i].copyTo(m8);
                blender->feed(iw16s, m8, corners[i]);
            }
            Mat res16s, resMask;
            blender->blend(res16s, resMask);
            res16s.convertTo(pano8out, CV_8U);
        }
        if (pano8out.empty()) {
            report(0.0, @"OpenCV warp produced empty canvas");
            CGColorSpaceRelease(workingCS); return nil;
        }
    } catch (const cv::Exception &e) {
        report(0.0, [NSString stringWithFormat:@"OpenCV: %s", e.err.c_str()]);
        CGColorSpaceRelease(workingCS); return nil;
    } catch (...) { CGColorSpaceRelease(workingCS); return nil; }
    imgs8.clear();
    {
        Mat pGray, nzMask;
        cvtColor(pano8out, pGray, COLOR_BGR2GRAY);
        threshold(pGray, nzMask, 2, 255, THRESH_BINARY);
        int minX = nzMask.cols, minY = nzMask.rows, maxX = -1, maxY = -1; for (int r = 0; r < nzMask.rows; r++) { const uchar* row = nzMask.ptr<uchar>(r); for (int c = 0; c < nzMask.cols; c++) if (row[c] > 0) { if (c < minX) minX = c; if (c > maxX) maxX = c; if (r < minY) minY = r; if (r > maxY) maxY = r; } } cv::Rect nzBox = (maxX >= minX && maxY >= minY) ? cv::Rect(minX, minY, maxX - minX + 1, maxY - minY + 1) : cv::Rect();
        if (nzBox.width > 64 && nzBox.height > 64) {
            pano8out = pano8out(nzBox).clone();
            nzMask = nzMask(nzBox).clone();
        }
        if (autoCrop) {
            morphologyEx(nzMask, nzMask, MORPH_CLOSE, getStructuringElement(MORPH_ELLIPSE, cv::Size(15, 15)));
            cv::Rect candidate = findLargestInteriorRectFromMask(nzMask);
            if (candidate.width > pano8out.cols * 0.30 && candidate.height > pano8out.rows * 0.20) pano8out = pano8out(candidate).clone();
        }
    }
    report(0.95, @"Encoding panorama...");
    cv::Mat *outRGBA8 = new cv::Mat();
    cvtColor(pano8out, *outRGBA8, COLOR_BGR2RGBA);
    pano8out.release();
    CGDataProviderRef provider = CGDataProviderCreateWithData(outRGBA8, outRGBA8->data, outRGBA8->total() * outRGBA8->elemSize(), releaseMatCallback);
    CGImageRef cgOut = CGImageCreate(outRGBA8->cols, outRGBA8->rows, 8, 32, outRGBA8->step, workingCS, (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big, provider, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    CGColorSpaceRelease(workingCS);
    return cgOut;
}
@end
