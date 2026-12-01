# KurigramTweak

iOS ARM64 `.dylib` tweak for **Kurigram**, compiled automatically via GitHub Actions (`macos-14` + Xcode iOS SDK).

## How to build
1. Create a new repository on GitHub (e.g. `kurigram-tweak`).
2. Push this folder to GitHub:
   ```bash
   git init
   git add .
   git commit -m "Initial KurigramTweak"
   git branch -M main
   git remote add origin https://github.com/<YOUR_USERNAME>/kurigram-tweak.git
   git push -u origin main
   ```
3. Open the **Actions** tab on GitHub, wait ~30 seconds for **Build KurigramTweak.dylib** to finish, and download the `KurigramTweak-dylib` artifact.
