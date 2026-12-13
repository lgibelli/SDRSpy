# Code by others

| Folder | From | What was changed |
| --- | --- | --- |
| `airspyhf` | https://github.com/airspy/airspyhf, version 1.6.8 | Nothing. Built for Apple silicon as a static library. |
| `ft8_lib` | https://github.com/kgoba/ft8_lib, commit 9fec6ca39886edbf96f4f5e71edc76da5074e871 | Only the `ft8` folder is included. The app computes the spectrum itself. |
| `rnnoise` | https://github.com/xiph/rnnoise, commit 70f1d256acd4b34a572f999a05c87bf00b67730d | Only what is needed to run the small model. `rnnoise_data.c` was cut down to the function that reads the weights; they are in `weights.bin`, without the duplicates in floating point. |

The licences are in each folder and, all together, in `THIRD-PARTY.txt`.
