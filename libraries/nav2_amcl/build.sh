#!/bin/bash

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
source "${SCRIPT_DIR}/../common.sh"

PROJECT_NAME=nav2_amcl
STALIB_NAME=libnav2_amcl.a
DYNLIB_NAME=libnav2_amcl.so
DIR=$(pwd)

ROS_DISTRO=${ROS_DISTRO:-humble}
NAV2_REPO=${NAV2_REPO:-https://github.com/ros-navigation/navigation2.git}
NAV2_BRANCH=${NAV2_BRANCH:-${ROS_DISTRO}}

function ensure_ros_env() {
    if [ ! -f "/opt/ros/${ROS_DISTRO}/setup.bash" ]; then
        echo "ROS2 not found at /opt/ros/${ROS_DISTRO}. Please install ROS2 or set ROS_DISTRO."
        exit 1
    fi
    # shellcheck disable=SC1090
    source "/opt/ros/${ROS_DISTRO}/setup.bash"
}

function download() {
    if [[ ! -z "${DOCKER_CONTAINER:-}" ]]; then
        apt-get update && apt-get install -y \
            curl \
            gnupg \
            lsb-release \
            software-properties-common \
            git \
            python3-colcon-common-extensions \
            python3-rosdep \
            python3-vcstool
        add-apt-repository -y universe
        if [ ! -f /usr/share/keyrings/ros-archive-keyring.gpg ]; then
            curl -sSL https://raw.githubusercontent.com/ros/rosdistro/master/ros.key \
                | gpg --dearmor -o /usr/share/keyrings/ros-archive-keyring.gpg
        fi
        if [ ! -f /etc/apt/sources.list.d/ros2.list ]; then
            echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/ros-archive-keyring.gpg] http://packages.ros.org/ros2/ubuntu $(. /etc/os-release && echo $UBUNTU_CODENAME) main" \
                > /etc/apt/sources.list.d/ros2.list
        fi
        apt-get update
        apt-get install -y "ros-${ROS_DISTRO}-ros-base"
        rosdep init || true
    fi

    cd $SRC
    if [ ! -d nav2 ]; then
        git clone --depth 1 -b "${NAV2_BRANCH}" "${NAV2_REPO}" nav2
    fi

    ensure_ros_env
    if command -v rosdep >/dev/null 2>&1 && [[ "${SKIP_ROSDEP:-}" != "1" ]]; then
        rosdep update
        rosdep install --from-paths nav2 --ignore-src -r -y --rosdistro "${ROS_DISTRO}"
    fi
}

function ensure_colcon() {
    if command -v colcon >/dev/null 2>&1; then
        return 0
    fi
    if [[ ! -z "${DOCKER_CONTAINER:-}" ]]; then
        apt-get update
        apt-get install -y python3-colcon-common-extensions
        if command -v colcon >/dev/null 2>&1; then
            return 0
        fi
    fi
    echo "colcon not found. Please install python3-colcon-common-extensions."
    exit 1
}

function build_lib() {
    ensure_ros_env
    ensure_colcon

    LIB_STORE_DIR=$WORK/lib
    rm -rf $LIB_STORE_DIR
    mkdir -p $LIB_STORE_DIR

    local ws=$WORK/colcon_ws
    rm -rf $ws
    mkdir -p $ws/src
    ln -snf $SRC/nav2 $ws/src/navigation2

    local build_args=(
        --packages-up-to nav2_amcl
        --merge-install
        --cmake-args
        -DCMAKE_C_COMPILER="$CC"
        -DCMAKE_CXX_COMPILER="$CXX"
        -DCMAKE_C_FLAGS="$CFLAGS -Wno-error=deprecated-declarations"
        -DCMAKE_CXX_FLAGS="$CXXFLAGS -Wno-error=deprecated-declarations"
        -DBUILD_TESTING=OFF
        -DCMAKE_POSITION_INDEPENDENT_CODE=ON
    )

    cd $ws
    colcon build "${build_args[@]}" -DBUILD_SHARED_LIBS=OFF || exit 1
    local static_src=$ws/install/lib/${STALIB_NAME}
    if [ ! -f "$static_src" ]; then
        static_src=$(find $ws/install $ws/build -name "lib*amcl*.a" -type f | head -n 1)
    fi
    if [ -z "$static_src" ] || [ ! -f "$static_src" ]; then
        local obj_dir=$ws/build/nav2_amcl
        local obj_files
        obj_files=$(find "$obj_dir" -name '*.o' -type f | tr '\n' ' ')
        if [ -n "$obj_files" ]; then
            ar rcs $LIB_STORE_DIR/${STALIB_NAME} $obj_files
        else
            echo "Cannot find static nav2_amcl library or objects under $ws/build/nav2_amcl"
            exit 1
        fi
    else
        cp -f "$static_src" $LIB_STORE_DIR/${STALIB_NAME}
    fi

    rm -rf $ws/build $ws/install $ws/log
    colcon build "${build_args[@]}" -DBUILD_SHARED_LIBS=ON || exit 1
    local shared_src=$ws/install/lib/${DYNLIB_NAME}
    if [ ! -f "$shared_src" ]; then
        shared_src=$(find $ws/install $ws/build -name "lib*amcl*.so" -type f | head -n 1)
    fi
    if [ -z "$shared_src" ] || [ ! -f "$shared_src" ]; then
        local obj_dir=$ws/build/nav2_amcl
        local obj_files
        obj_files=$(find "$obj_dir" -name '*.o' -type f | tr '\n' ' ')
        if [ -n "$obj_files" ]; then
            clang++ -shared -fPIC -o $LIB_STORE_DIR/${DYNLIB_NAME} $obj_files
        else
            echo "Cannot find shared nav2_amcl library or objects under $ws/build/nav2_amcl"
            exit 1
        fi
    else
        cp -f "$shared_src" $LIB_STORE_DIR/${DYNLIB_NAME}
    fi
}

function build_oss_fuzz() {
    :
}

function build_corpus() {
    mkdir -p ${LIB_BUILD}/corpus
}

function build_dict() {
    : > ${LIB_BUILD}/fuzzer.dict
}

function build_bc() {
    echo "Skip build_bc for nav2_amcl (no embedded bitcode)."
}

function copy_include() {
    local ws=$WORK/colcon_ws
    mkdir -p ${LIB_BUILD}/include
    cp -r $ws/install/include/nav2_amcl ${LIB_BUILD}/include/
}

build_all
