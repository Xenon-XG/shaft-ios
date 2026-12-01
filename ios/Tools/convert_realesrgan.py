#!/usr/bin/env python3
"""Convert Shaft's ncnn Real-ESRGAN anime x2 weights to a Core ML tile model."""

import argparse
import math
from pathlib import Path
import struct

import coremltools as ct
import numpy as np
from coremltools.models import datatypes
from coremltools.models.neural_network import NeuralNetworkBuilder

TILE = 128


def read_array(stream, count, dtype):
    dtype = np.dtype(dtype)
    return np.frombuffer(stream.read(count * dtype.itemsize), dtype=dtype).astype(np.float32)


def convert(parameters, weights, output):
    network = NeuralNetworkBuilder(
        [("data", datatypes.Array(1, 3, TILE, TILE))],
        [("output", datatypes.Array(1, 3, TILE * 2, TILE * 2))],
        disable_rank5_shape_mapping=True,
        use_float_arraytype=True,
    )
    aliases = {}
    channels = {"data": 3}
    lines = parameters.read_text().splitlines()
    if lines[0] != "7767517":
        raise ValueError("Expected ncnn text parameters")

    with weights.open("rb") as stream:
        for row in lines[2:]:
            operation, name, count_in, count_out, *args = row.split()
            n_in, n_out = int(count_in), int(count_out)
            inputs = [aliases.get(key, key) for key in args[:n_in]]
            outputs = args[n_in:n_in + n_out]
            fields = dict(item.split("=", 1) for item in args[n_in + n_out:])
            if operation == "Input":
                continue
            source, destination = inputs[0], outputs[0]
            if operation == "Split":
                aliases.update({key: source for key in outputs})
            elif operation == "Convolution":
                out_channels, kernel, count = (int(fields[key]) for key in ("0", "1", "6"))
                in_channels = channels[source]
                if count != math.prod((in_channels, out_channels, kernel, kernel)):
                    raise ValueError(f"Unexpected weights for {name}")
                if struct.unpack("<I", stream.read(4))[0] != 0x01306B47:
                    raise ValueError(f"Expected half-precision ncnn weights for {name}")
                filters = read_array(stream, count, "<f2")
                stream.read((-count * 2) % 4)
                bias = read_array(stream, out_channels, "<f4")
                filters = filters.reshape(out_channels, in_channels, kernel, kernel)
                network.add_convolution(
                    name, in_channels, out_channels, kernel, kernel, 1, 1,
                    "same", 1, filters.transpose(2, 3, 1, 0), bias, True,
                    input_name=source, output_name=destination,
                )
                channels[destination] = out_channels
            elif operation == "PReLU":
                count = int(fields["0"])
                slopes = read_array(stream, count, "<f4")
                network.add_activation(name, "PRELU", source, destination, params=slopes)
                channels[destination] = channels[source]
            elif operation == "PixelShuffle" and fields["0"] == "4":
                network.add_reorganize_data(name, source, destination, "PIXEL_SHUFFLE", 4)
            elif operation == "BinaryOp" and fields.get("0", "0") == "0":
                network.add_elementwise(name, inputs, destination, "ADD")
            elif operation == "Interp" and fields["0"] == "1" and float(fields["1"]) == 4:
                network.add_upsample(name, 4, 4, source, destination, mode="NN")
            elif operation == "Interp" and fields["0"] == "3" and float(fields["1"]) == 0.5:
                # The ncnn half-pixel bicubic kernel at 1/2 scale uses a = -0.75.
                # A separable four-tap convolution reproduces that sampling on each channel.
                padded = destination + "_padded"
                network.add_padding(name + "_pad", 1, 1, 1, 1, input_name=source,
                                    output_name=padded, padding_type="replication")
                taps = np.array([-3, 19, 19, -3], dtype=np.float32) / 32
                filters = np.repeat(np.outer(taps, taps)[:, :, None, None], 3, axis=3)
                network.add_convolution(
                    name, 1, 3, 4, 4, 2, 2, "valid", 3, filters, None, False,
                    input_name=padded, output_name=destination,
                )
            else:
                raise ValueError(f"Unsupported ncnn layer {operation}: {fields}")
        if stream.read(1):
            raise ValueError("Unread weights after the final layer")

    model = ct.models.MLModel(network.spec, skip_model_load=True)
    model.short_description = "Real-ESRGAN anime video x2 tile super-resolution"
    model.author = "Real-ESRGAN contributors. Core ML conversion for PixShaft for iOS"
    model.license = "BSD 3-Clause"
    model.save(str(output))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("param", type=Path)
    parser.add_argument("weights", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    convert(args.param, args.weights, args.output)
