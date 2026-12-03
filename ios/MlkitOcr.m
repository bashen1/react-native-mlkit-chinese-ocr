#import "MlkitOcr.h"

#import <React/RCTBridge.h>
#import <React/RCTLog.h>

#import <Photos/Photos.h>

#import <CoreGraphics/CoreGraphics.h>
#import <Vision/Vision.h>

@implementation MlkitOcr

RCT_EXPORT_MODULE()

static NSString *const detectionNoResultsMessage = @"Something went wrong";



NSMutableArray * getCornerPoints(NSArray *cornerPoints) {
    NSMutableArray *result = [NSMutableArray array];

    if (cornerPoints == nil) {
        return result;
    }

    for (NSValue *point in cornerPoints) {
        NSMutableDictionary *resultPoint = [NSMutableDictionary dictionary];
        [resultPoint setObject:[NSNumber numberWithFloat:point.CGPointValue.x] forKey:@"x"];
        [resultPoint setObject:[NSNumber numberWithFloat:point.CGPointValue.y] forKey:@"y"];
        [result addObject:resultPoint];
    }

    return result;
}

NSDictionary * getBounding(CGRect frame) {
    return @{
        @"top": @(frame.origin.y),
        @"left": @(frame.origin.x),
        @"width": @(frame.size.width),
        @"height": @(frame.size.height)
    };
}

NSMutableArray * cornerPointsFromBounding(CGRect frame) {
    NSMutableArray *result = [NSMutableArray array];

    CGPoint topLeft = CGPointMake(CGRectGetMinX(frame), CGRectGetMinY(frame));
    CGPoint topRight = CGPointMake(CGRectGetMaxX(frame), CGRectGetMinY(frame));
    CGPoint bottomRight = CGPointMake(CGRectGetMaxX(frame), CGRectGetMaxY(frame));
    CGPoint bottomLeft = CGPointMake(CGRectGetMinX(frame), CGRectGetMaxY(frame));

    for (NSValue *point in @[
             [NSValue valueWithCGPoint:topLeft],
             [NSValue valueWithCGPoint:topRight],
             [NSValue valueWithCGPoint:bottomRight],
             [NSValue valueWithCGPoint:bottomLeft]]) {
        NSMutableDictionary *resultPoint = [NSMutableDictionary dictionary];
        [resultPoint setObject:[NSNumber numberWithFloat:point.CGPointValue.x] forKey:@"x"];
        [resultPoint setObject:[NSNumber numberWithFloat:point.CGPointValue.y] forKey:@"y"];
        [result addObject:resultPoint];
    }

    return result;
}

// Vision 的 boundingBox 是归一化坐标（原点在左下），需转换为与 MLKit 一致的
// 左上角原点像素坐标系
CGRect convertBoundingBox(CGRect boundingBox, CGSize imageSize) {
    return CGRectMake(boundingBox.origin.x * imageSize.width,
                      (1 - boundingBox.origin.y - boundingBox.size.height) * imageSize.height,
                      boundingBox.size.width * imageSize.width,
                      boundingBox.size.height * imageSize.height);
}

CGImagePropertyOrientation cgImageOrientationFromUIImageOrientation(UIImageOrientation orientation) {
    switch (orientation) {
        case UIImageOrientationUp:
            return kCGImagePropertyOrientationUp;
        case UIImageOrientationDown:
            return kCGImagePropertyOrientationDown;
        case UIImageOrientationLeft:
            return kCGImagePropertyOrientationLeft;
        case UIImageOrientationRight:
            return kCGImagePropertyOrientationRight;
        case UIImageOrientationUpMirrored:
            return kCGImagePropertyOrientationUpMirrored;
        case UIImageOrientationDownMirrored:
            return kCGImagePropertyOrientationDownMirrored;
        case UIImageOrientationLeftMirrored:
            return kCGImagePropertyOrientationLeftMirrored;
        case UIImageOrientationRightMirrored:
            return kCGImagePropertyOrientationRightMirrored;
        default:
            return kCGImagePropertyOrientationUp;
    }
}

NSMutableDictionary * prepareOutput(NSArray<VNRecognizedTextObservation *> *observations, UIImage *image, NSDictionary *param) {
    NSMutableArray *output = [NSMutableArray array];
    CGSize imageSize = image.size;

    for (VNRecognizedTextObservation *observation in observations) {
        VNRecognizedText *recognizedText = [[observation topCandidates:1] firstObject];

        if (recognizedText == nil || recognizedText.string.length == 0) {
            continue;
        }

        CGRect frame = convertBoundingBox(observation.boundingBox, imageSize);
        NSArray *cornerPoints = cornerPointsFromBounding(frame);

        // Vision 只有 observation（行）一级粒度，映射为 1 个 block / 1 个 line / 1 个 element
        NSMutableDictionary *e = [NSMutableDictionary dictionary];
        e[@"text"] = recognizedText.string;
        e[@"cornerPoints"] = cornerPoints;
        e[@"bounding"] = getBounding(frame);

        NSMutableDictionary *l = [NSMutableDictionary dictionary];
        l[@"text"] = recognizedText.string;
        l[@"cornerPoints"] = cornerPoints;
        l[@"elements"] = [NSMutableArray arrayWithObject:e];
        l[@"bounding"] = getBounding(frame);

        NSMutableDictionary *b = [NSMutableDictionary dictionary];
        b[@"text"] = recognizedText.string;
        b[@"cornerPoints"] = cornerPoints;
        b[@"bounding"] = getBounding(frame);
        b[@"lines"] = [NSMutableArray arrayWithObject:l];
        [output addObject:b];
    }

    NSMutableDictionary *res = [NSMutableDictionary dictionary];
    res[@"textRecognition"] = output;

    NSString *base64Image = @"";
    NSUInteger imageSizeInBytes = 0;

    if (image) {
        NSData *imageData;
        NSNumber *compressionQuality = param[@"quality"];

        if (compressionQuality) {
            imageData = UIImageJPEGRepresentation(image, [compressionQuality doubleValue]);
        } else {
            imageData = UIImagePNGRepresentation(image);
        }

        if (imageData) {
            base64Image = [imageData base64EncodedStringWithOptions:0];
            imageSizeInBytes = [imageData length];
        }
    }

    res[@"base64Image"] = base64Image;
    res[@"imageSize"] = @(imageSizeInBytes);
    return res;
}

- (void)handleRecognizer:(UIImage *)image imagePath:(NSString *)imagePath funParam:(NSDictionary *)param resolver:(RCTPromiseResolveBlock)resolve rejecter:(RCTPromiseRejectBlock)reject {
    if (!image) {
        dispatch_async(dispatch_get_main_queue(), ^{
            RCTLog(@"No image found %@", imagePath);
            reject(@"no_image", @"No image path provided", nil);
        });
        return;
    }

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        @try {
            VNRecognizeTextRequest *request = [[VNRecognizeTextRequest alloc] initWithCompletionHandler:nil];
            request.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
            request.recognitionLanguages = @[@"zh-Hans", @"en-US"];
            request.usesLanguageCorrection = YES;

            CGImageRef cgImage = image.CGImage;

            if (cgImage == NULL) {
                @throw [NSException exceptionWithName:@"failure"
                                               reason:detectionNoResultsMessage
                                             userInfo:nil];
            }

            VNImageRequestHandler *handler =
                [[VNImageRequestHandler alloc] initWithCGImage:cgImage
                                                   orientation:cgImageOrientationFromUIImageOrientation(image.imageOrientation)
                                                       options:@{}];

            NSError *error = nil;
            [handler performRequests:@[request] error:&error];

            if (error != nil) {
                @throw [NSException exceptionWithName:@"failure"
                                               reason:error.localizedDescription
                                             userInfo:nil];
            }

            NSMutableDictionary *output = prepareOutput(request.results, image, param);
            dispatch_async(dispatch_get_main_queue(), ^{
                               resolve(output);
                           });
        } @catch (NSException *e) {
            NSString *errorString = e ? e.reason : detectionNoResultsMessage;
            NSDictionary *pData = @{
                    @"error": [NSMutableString stringWithFormat:@"On-Device text detection failed with error: %@", errorString],
            };
            dispatch_async(dispatch_get_main_queue(), ^{
                               resolve(pData);
                           });
        }
    });
}

- (void)handlePHAssets:(NSString *)imagePath funParam:(NSDictionary *)param resolver:(RCTPromiseResolveBlock)resolve rejecter:(RCTPromiseRejectBlock)reject {
    [PHPhotoLibrary requestAuthorization:^(PHAuthorizationStatus status) {
        if (status == PHAuthorizationStatusAuthorized) {
            NSString *localIdentifier = [imagePath substringFromIndex:5];
            PHFetchResult<PHAsset *> *fetchResult = [PHAsset fetchAssetsWithLocalIdentifiers:@[localIdentifier]
                                                                                     options:nil];

            if (fetchResult.count == 0) {
                dispatch_async(dispatch_get_main_queue(), ^{
                                   RCTLog(@"No image found %@", imagePath);
                                   reject(@"no_image", @"No image path provided", nil);
                               });
                return;
            }

            PHAsset *asset = fetchResult.firstObject;

            if (asset) {
                PHImageManager *imageManager = [PHImageManager defaultManager];
                PHImageRequestOptions *options = [[PHImageRequestOptions alloc] init];
                options.deliveryMode = PHImageRequestOptionsDeliveryModeHighQualityFormat;
                options.resizeMode = PHImageRequestOptionsResizeModeExact;

                [imageManager requestImageForAsset:asset
                                        targetSize:PHImageManagerMaximumSize
                                       contentMode:PHImageContentModeDefault
                                           options:options
                                     resultHandler:^(UIImage *_Nullable result, NSDictionary *_Nullable info) {
                    if (result) {
                        [self handleRecognizer:result
                                     imagePath:imagePath
                                      funParam:param
                                      resolver:resolve
                                      rejecter:reject];
                    } else {
                        dispatch_async(dispatch_get_main_queue(), ^{
                                           RCTLog(@"No image found %@", imagePath);
                                           reject(@"no_image", @"No image path provided", nil);
                                       });
                        return;
                    }
                }];
            } else {
                dispatch_async(dispatch_get_main_queue(), ^{
                                   RCTLog(@"No image found %@", imagePath);
                                   reject(@"no_image", @"No image path provided", nil);
                               });
                return;
            }
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                               RCTLog(@"No Photo Library Permissions%@", imagePath);
                               reject(@"no_permissions", @"No photo library permissions", nil);
                           });
            return;
        }
    }];
}

- (void)handleAuthStatus:(PHAuthorizationStatus)status resolver:(RCTPromiseResolveBlock)resolve rejecter:(RCTPromiseRejectBlock)reject {
    switch (status) {
        case PHAuthorizationStatusAuthorized: {
            // 已授权，可以访问相册
            NSDictionary *ret = @{
                    @"auth": @(YES),
                    @"code": @(1),
                    @"message": @"Authorized"
            };
            resolve(ret);
            break;
        }

        case PHAuthorizationStatusDenied: {
            // 拒绝
            NSDictionary *ret = @{
                    @"auth": @(NO),
                    @"code": @(-1),
                    @"message": @"Denied"
            };
            resolve(ret);
            break;
        }

        case PHAuthorizationStatusRestricted: {
            // 被拒绝或受限，不能访问相册
            NSDictionary *ret = @{
                    @"auth": @(NO),
                    @"code": @(-2),
                    @"message": @"Restricted"
            };
            resolve(ret);
            break;
        }

        case PHAuthorizationStatusNotDetermined: {
            // 尚未确定，请求访问相册权限
            NSDictionary *ret = @{
                    @"auth": @(NO),
                    @"code": @(-3),
                    @"message": @"NotDetermined"
            };
            resolve(ret);
            break;
        }

        default:
            break;
    }
}

RCT_REMAP_METHOD(detectFromUri, detectFromUri:(NSDictionary *)param resolver:(RCTPromiseResolveBlock)resolve rejecter:(RCTPromiseRejectBlock)reject) {
    NSString *imagePath = param[@"uri"];

    if (!imagePath) {
        RCTLog(@"No image uri provided");
        reject(@"wrong_arguments", @"No image uri provided", nil);
        return;
    }

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        if ([imagePath hasPrefix:@"ph://"]) {
            [self handlePHAssets:imagePath funParam:param resolver:resolve rejecter:reject];
        } else {
            NSData *imageData = [NSData dataWithContentsOfURL:[NSURL URLWithString:imagePath]];
            UIImage *image = [UIImage imageWithData:imageData];

            if (!image) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    RCTLog(@"No image found %@", imagePath);
                    reject(@"no_image", @"No image path provided", nil);
                });
                return;
            }

            [self handleRecognizer:image imagePath:imagePath funParam:param resolver:resolve rejecter:reject];
        }
    });
}

RCT_REMAP_METHOD(detectFromFile, detectFromFile:(NSDictionary *)param resolver:(RCTPromiseResolveBlock)resolve rejecter:(RCTPromiseRejectBlock)reject) {
    NSString *imagePath = param[@"uri"];

    if (!imagePath) {
        reject(@"wrong_arguments", @"No image path provided", nil);
        return;
    }

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        if ([imagePath hasPrefix:@"ph://"]) {
            [self handlePHAssets:imagePath funParam:param resolver:resolve rejecter:reject];
        } else {
            NSData *imageData = [NSData dataWithContentsOfFile:imagePath];
            UIImage *image = [UIImage imageWithData:imageData];

            if (!image) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    RCTLog(@"No image found %@", imagePath);
                    reject(@"no_image", @"No image path provided", nil);
                });
                return;
            }

            [self handleRecognizer:image imagePath:imagePath funParam:param resolver:resolve rejecter:reject];
        }
    });
}

RCT_REMAP_METHOD(checkAuth, checkAuth:(NSDictionary *)param resolver:(RCTPromiseResolveBlock)resolve rejecter:(RCTPromiseRejectBlock)reject) {
    // 检查相册权限状态
    PHAuthorizationStatus status = [PHPhotoLibrary authorizationStatus];

    [self handleAuthStatus:status resolver:resolve rejecter:reject];
}


RCT_REMAP_METHOD(requestAuth, requestAuth:(NSDictionary *)param resolver:(RCTPromiseResolveBlock)resolve rejecter:(RCTPromiseRejectBlock)reject) {
    [PHPhotoLibrary requestAuthorization:^(PHAuthorizationStatus status) {
        [self handleAuthStatus:status
                      resolver:resolve
                      rejecter:reject];
    }];
}

@end
