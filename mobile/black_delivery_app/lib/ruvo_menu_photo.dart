import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';

Image ruvoMenuPhoto(
  String url, {
  required BoxFit fit,
  required int cacheWidth,
  bool gaplessPlayback = false,
  FilterQuality filterQuality = FilterQuality.medium,
  ImageLoadingBuilder? loadingBuilder,
  ImageErrorWidgetBuilder? errorBuilder,
}) {
  if (kIsWeb) {
    return Image.network(
      url,
      fit: fit,
      gaplessPlayback: gaplessPlayback,
      filterQuality: filterQuality,
      loadingBuilder: loadingBuilder,
      errorBuilder: errorBuilder,
      webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
    );
  }
  return Image(
    image: ResizeImage(
      CachedNetworkImageProvider(url),
      width: cacheWidth,
      allowUpscaling: false,
    ),
    fit: fit,
    gaplessPlayback: gaplessPlayback,
    filterQuality: filterQuality,
    loadingBuilder: loadingBuilder,
    errorBuilder: errorBuilder,
  );
}
