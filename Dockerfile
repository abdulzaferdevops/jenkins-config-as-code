# Lab 9: the Jenkins controller as code.
#
#   base     official Jenkins LTS 2.541.3 on Java 17 (the version running today)
#   docker   Docker CLI + buildx copied from the official docker:cli image (pinned),
#            so pipelines can use the host's Docker through the mounted socket
#   plugins  exactly the versions in plugins.txt, installed at build time
#   config   casc/jenkins.yaml (Configuration as Code) and casc/jobs.groovy (Job DSL)
#
# Secrets are NOT in the image: jenkins.yaml reads ${VARIABLES} from files mounted at
# /run/secrets when the container starts.

FROM docker:29.9.1-cli AS dockercli

FROM jenkins/jenkins:2.541.3-lts-jdk17

LABEL org.opencontainers.image.title="jenkins-ci-lab" \
      org.opencontainers.image.description="Lab 9: Jenkins controller rebuilt from code" \
      org.opencontainers.image.source="https://github.com/abdulzaferdevops/jenkins-config-as-code" \
      org.opencontainers.image.licenses="MIT"

COPY --from=dockercli /usr/local/bin/docker /usr/local/bin/docker
COPY --from=dockercli /usr/local/libexec/docker/cli-plugins/docker-buildx /usr/local/libexec/docker/cli-plugins/docker-buildx

COPY plugins.txt /usr/share/jenkins/ref/plugins.txt
RUN jenkins-plugin-cli --plugin-file /usr/share/jenkins/ref/plugins.txt

COPY casc/ /usr/share/jenkins/casc/

# No setup wizard: the configuration comes from code. PLUGINS_FORCE_UPGRADE makes the
# image's plugin versions win over whatever an existing JENKINS_HOME already contains.
ENV CASC_JENKINS_CONFIG=/usr/share/jenkins/casc/jenkins.yaml \
    PLUGINS_FORCE_UPGRADE=true \
    JAVA_OPTS="-Djenkins.install.runSetupWizard=false"
