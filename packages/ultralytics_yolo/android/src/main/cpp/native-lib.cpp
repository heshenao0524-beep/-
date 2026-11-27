// Ultralytics 🚀 AGPL-3.0 License - https://ultralytics.com/license

// app/src/main/cpp/native-lib.cpp

#include <jni.h>
#include <vector>
#include <algorithm>
#include <cmath>
#include <cfloat>
#include <cstdlib>
#include "depth-colorizer.h"

// Custom rectangle structure
struct Rect {
    float x;
    float y;
    float width;
    float height;
};

// Detected object structure
struct DetectedObject {
    Rect rect;
    int index;
    float confidence;
};

// Quicksort for descending order
static void qsort_descent_inplace(std::vector<DetectedObject>& objects, int left, int right) {
    int i = left;
    int j = right;
    float p = objects[(left + right) / 2].confidence;
    while (i <= j) {
        while (objects[i].confidence > p) i++;
        while (objects[j].confidence < p) j--;
        if (i <= j) {
            std::swap(objects[i], objects[j]);
            i++; j--;
        }
    }
    if (left < j) qsort_descent_inplace(objects, left, j);
    if (i < right) qsort_descent_inplace(objects, i, right);
}

static void qsort_descent_inplace(std::vector<DetectedObject>& objects) {
    if (!objects.empty())
        qsort_descent_inplace(objects, 0, objects.size() - 1);
}

// Calculate intersection area (common area of two rectangles)
static float intersection_area(const DetectedObject &a, const DetectedObject &b) {
    float ax1 = a.rect.x;
    float ay1 = a.rect.y;
    float ax2 = a.rect.x + a.rect.width;
    float ay2 = a.rect.y + a.rect.height;
    float bx1 = b.rect.x;
    float by1 = b.rect.y;
    float bx2 = b.rect.x + b.rect.width;
    float by2 = b.rect.y + b.rect.height;

    float interX1 = std::max(ax1, bx1);
    float interY1 = std::max(ay1, by1);
    float interX2 = std::min(ax2, bx2);
    float interY2 = std::min(ay2, by2);

    float interWidth = std::max(0.0f, interX2 - interX1);
    float interHeight = std::max(0.0f, interY2 - interY1);

    return interWidth * interHeight;
}

// Non-Maximum Suppression (NMS) implementation (for already sorted proposals)
static void nms_sorted_bboxes(const std::vector<DetectedObject>& objects, std::vector<int>& picked, float nms_threshold, int max_picked) {
    picked.clear();
    int n = objects.size();
    std::vector<float> areas(n);
    for (int i = 0; i < n; i++) {
        areas[i] = objects[i].rect.width * objects[i].rect.height;
    }
    for (int i = 0; i < n; i++) {
        const DetectedObject &a = objects[i];
        bool keep = true;
        for (int j = 0; j < (int)picked.size(); j++) {
            const DetectedObject &b = objects[picked[j]];
            float inter_area = intersection_area(a, b);
            float union_area = areas[i] + areas[picked[j]] - inter_area;
            if (union_area > 0 && (inter_area / union_area > nms_threshold)) {
                keep = false;
                break;
            }
        }
        if (keep) {
            picked.push_back(i);
            if (max_picked > 0 && (int)picked.size() >= max_picked) break;
        }
    }
}

extern "C"
JNIEXPORT jobjectArray JNICALL
Java_com_ultralytics_yolo_ObjectDetector_postprocess(
        JNIEnv *env,
        jobject thiz,
        jfloatArray recognitions,
        jint w, jint h,
        jfloat confidence_threshold,
        jfloat iou_threshold,
        jint num_items_threshold,
        jint num_classes) {

    // Read the flat [h x w] prediction tensor directly - one pin, no per-row marshaling or nested copies.
    jfloat *data = env->GetFloatArrayElements(recognitions, nullptr);
    if (data == nullptr) return NULL;

    // Extract box candidates (proposals); confidence first so box reads are skipped for rejected anchors
    std::vector<DetectedObject> proposals;
    for (int i = 0; i < w; ++i) {
        int class_index = 0;
        float class_score = -FLT_MAX;
        // Get each class score (class scores start at row 4)
        for (int c = 0; c < num_classes; c++) {
            float score = data[(c + 4) * w + i];
            if (score > class_score) {
                class_score = score;
                class_index = c;
            }
        }
        // Only add to candidates if score exceeds threshold
        if (class_score > confidence_threshold) {
            // Get center coordinates and width/height, convert to top-left coordinates
            float cx = data[i];
            float cy = data[w + i];
            float w_box = data[2 * w + i];
            float h_box = data[3 * w + i];

            DetectedObject obj;
            obj.rect.x = cx - w_box / 2;
            obj.rect.y = cy - h_box / 2;
            obj.rect.width = w_box;
            obj.rect.height = h_box;
            obj.index = class_index;
            obj.confidence = class_score;

            proposals.push_back(obj);
        }
    }
    env->ReleaseFloatArrayElements(recognitions, data, JNI_ABORT);

    // Sort by score
    qsort_descent_inplace(proposals);

    // Apply Non-Maximum Suppression (NMS)
    std::vector<int> picked;
    nms_sorted_bboxes(proposals, picked, iou_threshold, num_items_threshold);

    int count = std::min((int)picked.size(), (int)num_items_threshold);
    std::vector<DetectedObject> objects(count);
    for (int i = 0; i < count; i++) {
        objects[i] = proposals[picked[i]];
        // No additional conversion needed here for the Java version
    }

    // Return results as 2D array (each element: [x, y, width, height, confidence, class_index])
    jclass floatArrayCls = env->FindClass("[F");
    if (floatArrayCls == NULL) return NULL;
    jobjectArray objArray = env->NewObjectArray(objects.size(), floatArrayCls, NULL);
    if (objArray == NULL) return NULL;
    for (int i = 0; i < objects.size(); i++) {
        float box[6] = {
                objects[i].rect.x,
                objects[i].rect.y,
                objects[i].rect.width,
                objects[i].rect.height,
                objects[i].confidence,
                static_cast<float>(objects[i].index)
        };
        jfloatArray iarr = env->NewFloatArray(6);
        if (iarr == NULL) return NULL;
        env->SetFloatArrayRegion(iarr, 0, 6, box);
        env->SetObjectArrayElement(objArray, i, iarr);
        env->DeleteLocalRef(iarr);
    }
    return objArray;
}

extern "C"
JNIEXPORT jfloatArray JNICALL
Java_com_ultralytics_yolo_DepthEstimator_colorizeDepth(
        JNIEnv *env,
        jobject thiz,
        jfloatArray output,
        jintArray color_pixels,
        jintArray colors) {
    jfloat *depth = env->GetFloatArrayElements(output, nullptr);
    jint *pixels = env->GetIntArrayElements(color_pixels, nullptr);
    jint *color_table = env->GetIntArrayElements(colors, nullptr);
    if (depth == nullptr || pixels == nullptr || color_table == nullptr) {
        if (depth != nullptr) env->ReleaseFloatArrayElements(output, depth, JNI_ABORT);
        if (pixels != nullptr) env->ReleaseIntArrayElements(color_pixels, pixels, 0);
        if (color_table != nullptr) env->ReleaseIntArrayElements(colors, color_table, JNI_ABORT);
        return nullptr;
    }

    DepthRange range;
    const bool valid = colorize_depth(
            depth, env->GetArrayLength(output), pixels, color_table, range);

    env->ReleaseFloatArrayElements(output, depth, JNI_ABORT);
    env->ReleaseIntArrayElements(color_pixels, pixels, 0);
    env->ReleaseIntArrayElements(colors, color_table, JNI_ABORT);

    if (!valid) return nullptr;
    jfloat result_range[2] = {range.min, range.max};
    jfloatArray result = env->NewFloatArray(2);
    if (result != nullptr) env->SetFloatArrayRegion(result, 0, 2, result_range);
    return result;
}

// ---------------------------------------------------------------------------
// YUV_420_888 -> ARGB_8888 Bitmap.
//
// CameraX's OUTPUT_IMAGE_FORMAT_RGBA_8888 path costs ~30-50ms per frame on
// mid-range devices because the conversion happens on a CPU worker outside the
// analyzer. Converting YUV directly here is ~3-6ms for 640x480 and removes that
// hidden cost from the pipeline.
// ---------------------------------------------------------------------------
#include <android/bitmap.h>
#include <cstdint>

extern "C" JNIEXPORT jint JNICALL
Java_com_ultralytics_yolo_NativeImage_yuv420ToArgb(
        JNIEnv* env, jclass,
        jobject yBuffer, jobject uBuffer, jobject vBuffer,
        jint yRowStride, jint uvRowStride, jint uvPixelStride,
        jint width, jint height, jobject bitmap) {
    auto* yPlane = static_cast<uint8_t*>(env->GetDirectBufferAddress(yBuffer));
    auto* uPlane = static_cast<uint8_t*>(env->GetDirectBufferAddress(uBuffer));
    auto* vPlane = static_cast<uint8_t*>(env->GetDirectBufferAddress(vBuffer));
    if (yPlane == nullptr || uPlane == nullptr || vPlane == nullptr) return -1;

    AndroidBitmapInfo info;
    if (AndroidBitmap_getInfo(env, bitmap, &info) != ANDROID_BITMAP_RESULT_SUCCESS) return -2;
    if (info.format != ANDROID_BITMAP_FORMAT_RGBA_8888) return -3;

    void* pixels = nullptr;
    if (AndroidBitmap_lockPixels(env, bitmap, &pixels) != ANDROID_BITMAP_RESULT_SUCCESS) return -4;

    auto* out = static_cast<uint32_t*>(pixels);
    const int outStride = static_cast<int>(info.stride / 4);
    const int uvStride = uvPixelStride;

    for (int j = 0; j < height; ++j) {
        const uint8_t* yRow = yPlane + static_cast<size_t>(j) * yRowStride;
        const uint8_t* uRow = uPlane + static_cast<size_t>(j / 2) * uvRowStride;
        const uint8_t* vRow = vPlane + static_cast<size_t>(j / 2) * uvRowStride;
        uint32_t* outRow = out + static_cast<size_t>(j) * outStride;

        for (int i = 0; i < width; ++i) {
            const int Y = yRow[i];
            const int U = static_cast<int>(uRow[(i / 2) * uvStride]) - 128;
            const int V = static_cast<int>(vRow[(i / 2) * uvStride]) - 128;

            int r = Y + ((1436 * V) >> 10);
            int g = Y - ((352 * U + 731 * V) >> 10);
            int b = Y + ((1815 * U) >> 10);

            if (r < 0) r = 0; else if (r > 255) r = 255;
            if (g < 0) g = 0; else if (g > 255) g = 255;
            if (b < 0) b = 0; else if (b > 255) b = 255;

            // ARGB_8888 is stored as R,G,B,A bytes -> little-endian word 0xAABBGGRR.
            outRow[i] = 0xFF000000u | (static_cast<uint32_t>(b) << 16) |
                        (static_cast<uint32_t>(g) << 8) | static_cast<uint32_t>(r);
        }
    }

    AndroidBitmap_unlockPixels(env, bitmap);
    return 0;
}
