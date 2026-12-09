# Local model setup

## Get the model

The first public download is planned for GitHub Releases. A later Hugging Face
mirror can offer the same archive and checksum. Either source uses the import
steps below. This source checkout requires an existing compatible model folder
until the download is published.

## Verify and import

1. Download `spelltype-model-mac-arm64-stable-004.zip` and its companion
   `spelltype-model-mac-arm64-stable-004.zip.sha256` into the same directory.
2. From that directory, verify the archive in Terminal. Continue when the
   command reports `OK`.

   ```sh
   shasum -a 256 -c spelltype-model-mac-arm64-stable-004.zip.sha256
   ```

3. Extract the ZIP and select **Choose Model Folder…** in SpellType. Choose the
   extracted `model` folder containing `config.json`, the tokenizer and weights,
   and the hidden `.spelltype-artifact-install` receipt. Keep the receipt in that
   folder. If you already have the compatible folder, start here.

SpellType verifies the exact model files before installing them in its own
application support directory. Allow about 5.1 GB for the ZIP, extracted
files, and installed copy during setup.

## Model provenance

SpellType uses a LoRA-adapted [Ai2 OLMo 2 1B model](https://huggingface.co/allenai/OLMo-2-0425-1B)
at upstream revision `a1847dff35000b4271fa70afc5db10fd29fedbdf`. The adapted
weights were fused and quantized to 8-bit affine with a group size of 64.
The model continues a raw text prefix. The recorded adaptation procedure used
human-authored synthetic data. The retained corpus has 560 training, 118
validation, and 200 sealed evaluation cases.

The source checkout includes the [synthetic quality corpus](../Tools/AutocompleteQualityCorpus/README.md)
and deterministic replays. The code license and the model artifacts have
separate provenance and terms.
