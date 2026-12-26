"""Render one private MapWarper OWS request using Python MapScript."""

import json
from pathlib import Path
import signal
import sys

import mapscript


def render(payload):
    map_obj = mapscript.mapObj(str(Path(__file__).with_name("wms.map")))
    map_obj.web.metadata.set("wms_onlineresource", payload["online_resource"])

    for source in payload["rasters"]:
        layer = mapscript.layerObj(map_obj)
        layer.name = source["name"]
        layer.type = mapscript.MS_LAYER_RASTER
        layer.status = mapscript.MS_ON
        layer.addProcessing("RESAMPLE=BILINEAR")
        layer.setProcessingKey("CLOSE_CONNECTION", "ALWAYS")
        if "tileindex" in source:
            layer.tileindex = source["tileindex"]
            layer.tileitem = "Location"
        else:
            layer.data = source["filename"]

        layer.metadata.set("wms_title", source["title"])
        layer.metadata.set("wms_srs", "EPSG:4326 EPSG:3857 EPSG:4269 EPSG:900913")
        layer.metadata.set("wcs_formats", "GEOTIFF")
        for key, value in source.get("metadata", {}).items():
            layer.metadata.set(key, value)

    request = mapscript.OWSRequest()
    for key, value in payload["parameters"].items():
        request.setParameter(key, value)

    mapscript.msIO_installStdoutToBuffer()
    try:
        dispatch_error = None
        try:
            status = map_obj.OWSDispatch(request)
        except mapscript.MapServerError as error:
            # Some versions raise after writing an OGC exception to the buffer.
            dispatch_error = error
            status = mapscript.MS_FAILURE

        content_type = mapscript.msIO_stripStdoutBufferContentType()
        body = mapscript.msIO_getStdoutBufferBytes()
        if status == mapscript.MS_DONE or not content_type or not body:
            if dispatch_error is not None:
                raise dispatch_error
            raise RuntimeError("MapScript did not return an OWS response")
        return content_type, bytes(body)
    finally:
        mapscript.msIO_resetHandlers()


if __name__ == "__main__":
    # Bound a stalled native render without keeping a Rails thread waiting forever.
    signal.alarm(30)
    content_type, body = render(json.load(sys.stdin))
    sys.stdout.buffer.write(content_type.encode("ascii") + b"\n" + body)
