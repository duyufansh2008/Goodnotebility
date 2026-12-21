"""Check Xcode's folder inputs before copying them into a device workspace."""
from pathlib import Path
import subprocess


ROOTS = ("MilesWrite", "MilesWriteTests", "MilesWriteUITests")
PRIVATE = {".p8", ".p12", ".mobileprovision", ".keychain-db"}


def verify(ios):
    def git(*args):
        return subprocess.check_output(["git", *args, "--", *ROOTS], cwd=ios, timeout=20)

    # The normal clean-checkout check excludes ignored files. rsync and
    # synchronized Xcode groups can still pick those up from the filesystem.
    if git("ls-files", "-z", "--others"):
        raise ValueError("Untracked or ignored file in an Xcode target folder")
    git("diff", "--quiet", "--no-ext-diff", "HEAD")
    for folder in ROOTS:
        root = ios / folder
        if root.is_symlink() or not root.is_dir():
            raise ValueError("Missing or linked Xcode target folder")
        for path in root.rglob("*"):
            if path.is_symlink() or not (path.is_file() or path.is_dir()):
                raise ValueError("Unexpected link or special file in an Xcode target folder")
            if path.suffix.lower() in PRIVATE:
                raise ValueError("Signing material cannot be a target resource")


if __name__ == "__main__":
    verify(Path(__file__).resolve().parents[1])
