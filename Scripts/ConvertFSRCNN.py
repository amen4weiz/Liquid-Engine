#!/usr/bin/env python3
"""Regenerate the bundled Core ML photo model. No Python dependencies at runtime.

Install once in a local environment from the project directory (Python 3.9).
  python3 -m venv .build/fsrcnn
  .build/fsrcnn/bin/python -m pip install coremltools==8.3.0 numpy==1.26.4 protobuf==4.25.8
  .build/fsrcnn/bin/python -m pip install --no-deps tensorboard==2.19.0
  .build/fsrcnn/bin/python Scripts/ConvertFSRCNN.py
"""

from hashlib import sha256
from pathlib import Path
from urllib.request import urlopen

import numpy as np
from coremltools.models import datatypes
from coremltools.models.neural_network import NeuralNetworkBuilder
from coremltools.proto import FeatureTypes_pb2
from tensorboard.compat.proto.graph_pb2 import GraphDef


REV = "6a4812c4ef1c4f5947d79beafa32a05a6eb4a94d"
REPO = "Saafke/FSRCNN_Tensorflow"
DIGEST = "366b33f0084c7b3f2bf6724f0a2c77bca94fcec9d7b6d72389d330073b380d5c"
RESOURCES = Path(__file__).resolve().parents[1] / "Resources"
SIZE = 256


def download(path, expected):
    with urlopen(f"https://raw.githubusercontent.com/{REPO}/{REV}/{path}", timeout=30) as source:
        data = source.read(65536)
    if sha256(data).hexdigest() != expected:
        raise ValueError(f"Bad checksum for {path}")
    return data


def weights(data):
    graph = GraphDef()
    graph.ParseFromString(data)
    for node in graph.node:
        if node.name.startswith(("alpha", "b", "f")) and node.op == "Const":
            tensor = node.attr["value"].tensor
            dims = [int(d.size) for d in tensor.tensor_shape.dim]
            raw = (np.frombuffer(tensor.tensor_content, dtype="<f4") if tensor.tensor_content
                   else np.asarray(tensor.float_val, dtype="<f4"))
            yield node.name, raw.reshape(dims)


def bicubic(x):
    # OpenCV INTER_CUBIC sampled at pixel centres.
    x = abs(x)
    if x < 1:
        return 1.25 * x**3 - 2.25 * x**2 + 1
    if x < 2:
        return -0.75 * x**3 + 3.75 * x**2 - 6 * x + 3
    return 0


def convert(tensors):
    builder = NeuralNetworkBuilder(
        [("source", datatypes.Array(3, SIZE, SIZE))],
        [("photo", datatypes.Array(3, SIZE * 2, SIZE * 2))])
    builder.set_pre_processing_parameters(image_input_names=["source"], image_scale=1 / 255)
    spec = builder.spec
    spec.specificationVersion = 4
    desc = spec.description
    desc.metadata.author = "Saafke/FSRCNN_Tensorflow. Core ML conversion by Liquid Engine."
    desc.metadata.shortDescription = "FSRCNN 2x super-resolution with bicubic chrominance"
    desc.metadata.license = "Apache-2.0"
    desc.metadata.userDefined["source"] = f"https://github.com/{REPO}/blob/{REV}/models/FSRCNN_x2.pb"
    output = desc.output[0].type.imageType
    output.colorSpace = FeatureTypes_pb2.ImageFeatureType.RGB
    output.width = output.height = SIZE * 2

    def conv(name, source, filt, bias=None):
        height, width, channels, outputs = filt.shape
        builder.add_convolution(name, channels, outputs, height, width, 1, 1, "same",
                                1, filt, bias, bias is not None, input_name=source, output_name=name)
        return name

    # FSRCNN was trained on normalised BT.601 luma, for which the upstream
    # inference program uses OpenCV COLOR_BGR2YCrCb. Preserve its 8 trained
    # layers, including per-channel PReLUs and the shared final scalar bias.
    y = np.array([0.299, 0.587, 0.114], dtype=np.float32)
    previous = conv("luma", "source", y.reshape(1, 1, 3, 1))
    for i in range(1, 9):
        bias = tensors[f"b{i}"]
        if i == 8:
            bias = np.repeat(bias, 4)
        previous = conv(f"conv{i}", previous, tensors[f"f{i}"], bias)
        if i != 8:
            builder.add_activation(f"prelu{i}", "PRELU", previous, f"out{i}", tensors[f"alpha{i}"])
            previous = f"out{i}"

    # Reconstruct RGB as predicted Y + interpolated (RGB - Y). Four pixel
    # phases correspond to TF depth_to_space in NHWC order. Doing this in
    # the model avoids a second colour pass over the photo in Swift.
    phases = np.repeat(np.eye(4, dtype=np.float32), 3, axis=1)
    conv("light", previous, (phases * 255).reshape(1, 1, 4, 12))
    chroma = np.zeros((5, 5, 3, 12), dtype=np.float32)
    difference = np.eye(3) - y[:, None]
    for phase in range(4):
        dx, dy = (phase % 2 - 0.5) / 2, (phase // 2 - 0.5) / 2
        for row in range(5):
            for col in range(5):
                coeff = bicubic(row - 2 - dy) * bicubic(col - 2 - dx)
                chroma[row, col, :, phase * 3:phase * 3 + 3] = 255 * coeff * difference
    conv("chroma", "source", chroma)
    builder.add_elementwise("combine", ["light", "chroma"], "rgb", "ADD")
    builder.add_reorganize_data("shuffle", "rgb", "photo", "DEPTH_TO_SPACE", 2)
    return spec.SerializeToString(deterministic=True)


if __name__ == "__main__":
    src = download("models/FSRCNN_x2.pb", DIGEST)
    license_text = download("LICENSE", "c71d239df91726fc519c6eb72d318ec65820627232b2f796219e87dcf35d0ab4")
    model = convert(dict(weights(src)))
    (RESOURCES / "FSRCNNx2.mlmodel").write_bytes(model)
    (RESOURCES / "FSRCNN-LICENSE.txt").write_bytes(license_text)
    print("FSRCNNx2.mlmodel", sha256(model).hexdigest())
