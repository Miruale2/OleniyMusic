import time
from music.db import initialize

if __name__ == "__main__":
    for attempt in range(90):
        try:
            initialize()
            print("Schema ready.", flush=True)
            break
        except Exception:
            if attempt == 89:
                raise RuntimeError("Could not initialize MySQL schema") from None
            time.sleep(2)
