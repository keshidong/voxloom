from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().with_name("prepare-app.sh")


class AppPreparationTest(unittest.TestCase):
    def test_default_prepares_and_builds_voxloom(self):
        self.check_preparation(None, includes_weights=True, app_name="Voxloom.app")

    def test_prepare_only_stages_resources_without_building_an_app(self):
        self.check_preparation("--prepare-only", includes_weights=True)

    def test_runtime_only_prepares_engines_without_downloading_model_weights(self):
        self.check_preparation("--runtime-only", includes_weights=False)

    def check_preparation(self, mode, includes_weights, app_name=None):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            scripts = root / "scripts"
            scripts.mkdir()
            shutil.copy2(SCRIPT, scripts / SCRIPT.name)
            (root / ".runtime").mkdir()
            (root / ".runtime/asr_zh.wav").touch()

            # Stand-ins for the resource installation and app build boundaries.
            shell = """
                bash() {
                    if [ "$1" = scripts/prepare-whisper.sh ]; then
                        case "${2:-}" in
                            --runtime-only) ;;
                            silero-v5.1.2) touch .runtime/vad-weights ;;
                            *) echo "unavailable legacy speech weights: $2" >&2; return 1 ;;
                        esac
                    fi
                }
                shasum() { echo '46dbc998c9d1d48111267c40741dd3200f2e5bcf4075f8c4c97f4451160dce50  asr_zh.wav'; }
                python3() {
                    case "$1" in
                        scripts/prepare-qwen.py)
                            mkdir .runtime/qwen-asr-runtime
                            if [ "${2:-}" != --runtime-only ]; then
                                touch .runtime/qwen-weights
                            fi
                            ;;
                        scripts/package-app.py) mkdir 'Voxloom.app' ;;
                        scripts/make-demo.py) mkdir 'voxloom 0.3.2.app' ;;
                    esac
                }
                source "$0" "$@"
            """
            command = ["/bin/bash", "-c", shell, str(scripts / SCRIPT.name)]
            if mode:
                command.append(mode)
            subprocess.run(command, cwd=root, check=True, capture_output=True, text=True)

            self.assertTrue((root / ".runtime/qwen-asr-runtime").is_dir())
            self.assertEqual((root / ".runtime/vad-weights").exists(), includes_weights)
            self.assertEqual((root / ".runtime/qwen-weights").exists(), includes_weights)
            self.assertEqual([app.name for app in root.glob("*.app")], [app_name] if app_name else [])


if __name__ == "__main__":
    unittest.main()
