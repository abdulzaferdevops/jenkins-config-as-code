// Lab 9: jenkins-config-as-code
// CI for the Jenkins controller itself: lint, build the image, then boot it with dummy
// secrets and check that the running Jenkins has exactly the jobs and credentials that
// casc/ declares. A configuration typo fails here, not on the real controller.

@Library('ci-labs@v1.0.0') _

pipeline {
  agent any

  options {
    disableConcurrentBuilds()
    buildDiscarder(logRotator(numToKeepStr: '20'))
    timeout(time: 30, unit: 'MINUTES')
  }

  triggers {
    githubPush()
  }

  environment {
    HADOLINT_IMAGE   = 'hadolint/hadolint:v2.12.0'
    SHELLCHECK_IMAGE = 'koalaman/shellcheck:v0.10.0'
  }

  stages {
    stage('Preflight') {
      steps {
        script {
          labPreflight(docker: true)
          env.IMAGE = "jenkins-ci-lab:casc-${env.GIT_COMMIT.substring(0, 7)}"
          currentBuild.displayName = "#${env.BUILD_NUMBER} ${env.GIT_COMMIT.substring(0, 7)}"
        }
      }
    }

    stage('Lint') {
      steps {
        // Files go in on stdin: the lint containers get no volumes at all
        sh '''
          docker run --rm -i --entrypoint /bin/hadolint "$HADOLINT_IMAGE" --failure-threshold warning - < Dockerfile
          echo "hadolint: clean"
          for f in scripts/*.sh; do
            docker run --rm -i "$SHELLCHECK_IMAGE" --severity=warning - < "$f" || { echo "shellcheck failed: $f"; exit 1; }
          done
          echo "shellcheck: clean"
          lines=$(grep -c . plugins.txt)
          bad=$(grep -vcE '^[a-z0-9._-]+:[A-Za-z0-9._+-]+$' plugins.txt || true)
          [ "$bad" = 0 ] || { echo "plugins.txt: $bad line(s) are not name:version"; exit 1; }
          echo "plugins.txt: $lines pinned plugins"
        '''
      }
    }

    stage('Build image') {
      steps {
        sh 'docker build --pull -t "$IMAGE" .'
      }
    }

    stage('Boot test') {
      steps {
        sh 'bash scripts/boot-test.sh "$IMAGE"'
      }
    }
  }

  post {
    success {
      sh 'docker tag "$IMAGE" jenkins-ci-lab:casc-latest && echo "tagged $IMAGE as jenkins-ci-lab:casc-latest"'
      script {
        currentBuild.description = "image ${env.IMAGE}: boot test passed"
      }
    }
  }
}
