import sys
from src import utils

# TODO: add argument parsing
def main():
    print(utils.greet(sys.argv[1] if len(sys.argv) > 1 else "world"))

if __name__ == "__main__":
    main()
